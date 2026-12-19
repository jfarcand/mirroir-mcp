/*
 * Copyright 2026 Async-IO.org
 *
 * Licensed under the Apache License, Version 2.0 (the "License"); you may not
 * use this file except in compliance with the License. You may obtain a copy of
 * the License at
 *
 * http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
 * WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
 * License for the specific language governing permissions and limitations under
 * the License.
 */
// ABOUTME: The real terminal: the tty checks, raw mode and the alternate screen, restore, OSC 52 and key waits.
// ABOUTME: restore() takes no session lock, so Swift's signal queue can call it while a key wait blocks.

//! The real terminal: open, restore, clipboard and key waits.

use std::env;
use std::error::Error as StdError;
use std::io::{self, IsTerminal, Stdout, Write, stdin, stdout};
use std::panic;
use std::sync::Once;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use ratatui::backend::{Backend, CrosstermBackend};
use ratatui::crossterm::cursor::{Hide, Show};
use ratatui::crossterm::event::{poll, read};
use ratatui::crossterm::execute;
use ratatui::crossterm::terminal::{
    EnterAlternateScreen, LeaveAlternateScreen, disable_raw_mode, enable_raw_mode,
};

use crate::error::{Result, TuiError};
use crate::keys::Action;
use crate::session::Session;

/// Whether this process holds the terminal in raw mode on the alternate screen.
static ACTIVE: AtomicBool = AtomicBool::new(false);
/// Installs the panic hook once per process.
static PANIC_HOOK: Once = Once::new();
/// The base64 alphabet of OSC 52 payloads.
const BASE64: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

/// Decides whether the app can draw: both ends must be terminals, and `TERM` set and not `dumb`.
///
/// # Errors
/// [`TuiError::NotATerminal`] or [`TuiError::DumbTerminal`].
pub fn check_terminal(stdin_is_tty: bool, stdout_is_tty: bool, term: Option<&str>) -> Result<()> {
    if !stdin_is_tty || !stdout_is_tty {
        return Err(TuiError::NotATerminal);
    }
    match term {
        Some(name) if !name.is_empty() && name != "dumb" => Ok(()),
        _ => Err(TuiError::DumbTerminal),
    }
}

/// Whether this session runs over ssh, where only OSC 52 reaches the person's clipboard.
#[must_use]
pub fn is_ssh(env: impl Fn(&str) -> Option<String>) -> bool {
    ["SSH_CONNECTION", "SSH_TTY"]
        .into_iter()
        .any(|name| env(name).is_some_and(|value| !value.is_empty()))
}

/// Reads an environment variable of this process.
#[must_use]
pub fn process_env(name: &str) -> Option<String> {
    env::var(name).ok()
}

/// Opens the real terminal: raw mode, the alternate screen, the cursor hidden, the panic hook set.
///
/// # Errors
/// [`TuiError::NotATerminal`] or [`TuiError::DumbTerminal`] from [`check_terminal`];
/// [`TuiError::Terminal`] when a step fails, after rolling back what was done.
pub fn open() -> Result<CrosstermBackend<Stdout>> {
    let term = process_env("TERM");
    check_terminal(
        stdin().is_terminal(),
        stdout().is_terminal(),
        term.as_deref(),
    )?;
    PANIC_HOOK.call_once(|| {
        let previous = panic::take_hook();
        panic::set_hook(Box::new(move |info| {
            restore();
            previous(info);
        }));
    });
    enable_raw_mode().map_err(|source| TuiError::Terminal {
        operation: "raw mode",
        source,
    })?;
    ACTIVE.store(true, Ordering::SeqCst);
    if let Err(source) = execute!(stdout(), EnterAlternateScreen, Hide) {
        restore();
        return Err(TuiError::Terminal {
            operation: "alternate screen",
            source,
        });
    }
    Ok(CrosstermBackend::new(stdout()))
}

/// Gives the terminal back: raw mode off, the main screen, the cursor shown.
///
/// Idempotent: it does nothing unless [`open`] took the terminal, so a call after `close` writes
/// nothing to a pipe. It takes no session lock; it waits only for crossterm's mode lock and
/// stdout, so it can wait behind a frame being written. Call it from a normal thread (Swift's
/// signal `DispatchSource` queue), not from an async signal handler: it is not
/// async-signal-safe. Failures are ignored, since there is nothing left to report them to.
pub fn restore() {
    if ACTIVE.swap(false, Ordering::SeqCst) {
        let raw = disable_raw_mode();
        let screen = execute!(stdout(), LeaveAlternateScreen, Show);
        drop((raw, screen));
    }
}

/// Waits up to `timeout` for an event and turns it into an action.
///
/// A copy over ssh writes OSC 52 to the terminal and returns none; elsewhere the copy action
/// goes to Swift, which writes the Mac's pasteboard.
///
/// # Errors
/// [`TuiError::Terminal`] when waiting or reading fails, or the OSC 52 write fails;
/// [`TuiError::Backend`] when a redraw fails.
pub fn next_action<B>(session: &mut Session<B>, timeout: Duration, ssh: bool) -> Result<Action>
where
    B: Backend,
    B::Error: StdError + Send + Sync + 'static,
{
    if !poll(timeout).map_err(|source| TuiError::Terminal {
        operation: "wait",
        source,
    })? {
        return Ok(Action::None);
    }
    let event = read().map_err(|source| TuiError::Terminal {
        operation: "read",
        source,
    })?;
    let action = session.handle_event(&event)?;
    finish_copy(session, action, ssh, &mut stdout())
}

/// Carries out a copy over ssh: writes OSC 52 to `out` and returns none. Any other action, and a
/// copy on this Mac (which Swift writes to the pasteboard), is returned as it is, writing nothing.
///
/// # Errors
/// [`TuiError::Terminal`] when the OSC 52 write fails.
pub fn finish_copy<B>(
    session: &Session<B>,
    action: Action,
    ssh: bool,
    out: &mut impl Write,
) -> Result<Action>
where
    B: Backend,
    B::Error: StdError + Send + Sync + 'static,
{
    let Action::Copy(target) = action else {
        return Ok(action);
    };
    if !ssh {
        return Ok(action);
    }
    if let Some(text) = session.copy_text(target) {
        write_osc52(out, text).map_err(|source| TuiError::Terminal {
            operation: "copy",
            source,
        })?;
    }
    Ok(Action::None)
}

/// Writes the OSC 52 sequence that sets the terminal's clipboard to `text`.
///
/// # Errors
/// The writer's error.
pub fn write_osc52(out: &mut impl Write, text: &str) -> io::Result<()> {
    out.write_all(osc52(text).as_bytes())?;
    out.flush()
}

/// The OSC 52 sequence that sets the clipboard to `text`.
#[must_use]
pub fn osc52(text: &str) -> String {
    format!("\x1b]52;c;{}\x07", base64(text.as_bytes()))
}

/// Standard base64 with padding.
#[must_use]
pub fn base64(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let first = chunk.first().copied().unwrap_or(0);
        let second = chunk.get(1).copied();
        let third = chunk.get(2).copied();
        let group = (u32::from(first) << 16)
            | (u32::from(second.unwrap_or(0)) << 8)
            | u32::from(third.unwrap_or(0));
        out.push(sextet(group >> 18));
        out.push(sextet(group >> 12));
        out.push(if second.is_some() {
            sextet(group >> 6)
        } else {
            '='
        });
        out.push(if third.is_some() { sextet(group) } else { '=' });
    }
    out
}

fn sextet(bits: u32) -> char {
    BASE64
        .get((bits & 0x3f) as usize)
        .map_or('=', |byte| char::from(*byte))
}
