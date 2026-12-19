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
// ABOUTME: The one terminal app of the process behind the C ABI: a session in a static Mutex.
// ABOUTME: A terminal failure tears the session down and restores the terminal; a refused snapshot keeps it.

//! The process-wide terminal app behind the C ABI.

use std::error::Error as StdError;
use std::io::Stdout;
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use ratatui::backend::{Backend, CrosstermBackend};

use crate::error::{Result, TuiError};
use crate::keys::Action;
use crate::session::{Session, system_clock};
use crate::state::State;
use crate::terminal::{self, is_ssh, process_env};
use crate::theme::{ColorMode, GlyphSet, Theme};

/// `open` flag: draw ASCII glyphs whatever the locale says.
pub const OPEN_FLAG_ASCII: u32 = 1;
/// `open` flag: draw no colour whatever the environment says.
pub const OPEN_FLAG_MONO: u32 = 1 << 1;
/// Every flag `open` knows.
const KNOWN_FLAGS: u32 = OPEN_FLAG_ASCII | OPEN_FLAG_MONO;

/// The session on the real terminal.
type Live = Session<CrosstermBackend<Stdout>>;

/// The open session, if any. `restore` never takes this lock.
static SESSION: Mutex<Option<Live>> = Mutex::new(None);

fn lock() -> MutexGuard<'static, Option<Live>> {
    SESSION.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Applies `open` flags to a detected theme.
#[must_use]
pub const fn apply_flags(theme: Theme, flags: u32) -> Theme {
    let colors = if flags & OPEN_FLAG_MONO == 0 {
        theme.colors
    } else {
        ColorMode::Mono
    };
    let glyphs = if flags & OPEN_FLAG_ASCII == 0 {
        theme.glyphs
    } else {
        GlyphSet::Ascii
    };
    Theme::new(colors, glyphs)
}

/// Opens the terminal app.
///
/// # Errors
/// [`TuiError::BadFlags`], [`TuiError::AlreadyOpen`], or what [`terminal::open`] returns.
pub fn open(flags: u32) -> Result<()> {
    let unknown = flags & !KNOWN_FLAGS;
    if unknown != 0 {
        return Err(TuiError::BadFlags { flags: unknown });
    }
    let mut slot = lock();
    if slot.is_some() {
        return Err(TuiError::AlreadyOpen);
    }
    let theme = apply_flags(Theme::detect(process_env), flags);
    let backend = terminal::open()?;
    match Session::new(backend, theme, system_clock) {
        Ok(session) => {
            *slot = Some(session);
            Ok(())
        }
        Err(error) => {
            terminal::restore();
            Err(error)
        }
    }
}

/// Draws a JSON snapshot given as bytes (`None` for a null pointer). The bytes are parsed before
/// the session is looked up.
///
/// # Errors
/// What [`draw_into`] returns; a terminal or backend failure also restores the terminal.
pub fn draw(json: Option<&[u8]>) -> Result<()> {
    let result = draw_into(&mut lock(), json);
    if result.as_ref().is_err_and(TuiError::ends_session) {
        terminal::restore();
    }
    result
}

/// Draws a JSON snapshot into the session in `slot`.
///
/// A snapshot that is null, not UTF-8 or not of the snapshot shape is refused and leaves the
/// session and its last frame as they were; only an error that [`TuiError::ends_session`]
/// empties the slot.
///
/// # Errors
/// [`TuiError::NullState`], [`TuiError::StateNotUtf8`], [`TuiError::BadState`],
/// [`TuiError::NotOpen`], or a drawing failure.
pub fn draw_into<B>(slot: &mut Option<Session<B>>, json: Option<&[u8]>) -> Result<()>
where
    B: Backend,
    B::Error: StdError + Send + Sync + 'static,
{
    let result = json
        .ok_or(TuiError::NullState)
        .and_then(|bytes| str::from_utf8(bytes).map_err(|source| TuiError::StateNotUtf8 { source }))
        .and_then(State::from_json)
        .and_then(|state| slot.as_mut().ok_or(TuiError::NotOpen)?.draw(state));
    if result.as_ref().is_err_and(TuiError::ends_session) {
        *slot = None;
    }
    result
}

/// Waits up to `timeout_ms` for a key and returns what it means.
///
/// A failure closes the session, restores the terminal and returns [`Action::Failed`] with the
/// error's code; no open session gives `Failed` with the `NOT_OPEN` code.
#[must_use]
pub fn next_action(timeout_ms: u32) -> Action {
    let mut slot = lock();
    let Some(session) = slot.as_mut() else {
        return Action::Failed(TuiError::NotOpen.code());
    };
    let ssh = is_ssh(process_env);
    match terminal::next_action(session, Duration::from_millis(u64::from(timeout_ms)), ssh) {
        Ok(action) => action,
        Err(error) => {
            *slot = None;
            terminal::restore();
            Action::Failed(error.code())
        }
    }
}

/// Closes the terminal app and restores the terminal.
///
/// # Errors
/// [`TuiError::NotOpen`] when nothing is open (the terminal is restored all the same).
pub fn close() -> Result<()> {
    let session = lock().take();
    terminal::restore();
    session.map(drop).ok_or(TuiError::NotOpen)
}
