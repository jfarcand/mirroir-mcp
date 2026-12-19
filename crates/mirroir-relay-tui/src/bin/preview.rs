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
// ABOUTME: `cargo run -p mirroir-relay-tui --bin preview [screen]`: every screen from sample states, no Swift.
// ABOUTME: Tab and left/right switch screens, other keys show the Action they would return, Esc or q quits.

//! Interactive preview of the `mirroir-mcp relay` screens, drawn from built-in sample states.
//!
//! A development tool: it is never installed or shipped. It opens the real terminal through the
//! library's own open and restore, so what it shows is what Swift will show.

use std::env;
use std::io::Stdout;
use std::process::ExitCode;
use std::time::Duration;

use mirroir_relay_tui::error::{Result, TuiError};
use mirroir_relay_tui::keys::Action;
use mirroir_relay_tui::samples::{self, SCREENS};
use mirroir_relay_tui::session::{Session, system_clock};
use mirroir_relay_tui::state::{MessageKind, Screen};
use mirroir_relay_tui::terminal::{self, process_env};
use mirroir_relay_tui::theme::Theme;
use ratatui::backend::CrosstermBackend;
use ratatui::crossterm::event::{Event, KeyCode, KeyEvent, KeyEventKind, KeyModifiers, poll, read};

/// How often the preview redraws while no key arrives, so countdowns move.
const TICK: Duration = Duration::from_millis(500);

fn main() -> ExitCode {
    let wanted = env::args().nth(1);
    let start = match wanted.as_deref() {
        None => 0,
        Some(name) => {
            if let Some(position) = SCREENS
                .iter()
                .position(|screen| samples::name(*screen) == name)
            {
                position
            } else {
                let names: Vec<&str> = SCREENS
                    .iter()
                    .map(|screen| samples::name(*screen))
                    .collect();
                eprintln!(
                    "preview: unknown screen `{name}`; one of: {}",
                    names.join(", ")
                );
                return ExitCode::from(2);
            }
        }
    };
    let result = terminal::open().and_then(|backend| {
        let outcome = drive(backend, start);
        terminal::restore();
        outcome
    });
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("preview: {error}");
            ExitCode::FAILURE
        }
    }
}

fn drive(backend: CrosstermBackend<Stdout>, start: usize) -> Result<()> {
    let mut session = Session::new(backend, Theme::detect(process_env), system_clock)?;
    let now = system_clock();
    let mut position = start;
    let mut status = help(screen_at(position));
    loop {
        let mut state = samples::sample(screen_at(position), now);
        state.message = Some(samples::message(MessageKind::Info, &status));
        session.draw(state)?;
        if !poll(TICK).map_err(|source| TuiError::Terminal {
            operation: "wait",
            source,
        })? {
            continue;
        }
        let event = read().map_err(|source| TuiError::Terminal {
            operation: "read",
            source,
        })?;
        if let Event::Key(key) = event
            && key.kind == KeyEventKind::Press
        {
            match key.code {
                KeyCode::Tab | KeyCode::Right => {
                    position = (position + 1) % SCREENS.len();
                    status = help(screen_at(position));
                    continue;
                }
                KeyCode::BackTab | KeyCode::Left => {
                    position = (position + SCREENS.len() - 1) % SCREENS.len();
                    status = help(screen_at(position));
                    continue;
                }
                KeyCode::Char('q') => return Ok(()),
                KeyCode::Char('c') if key.modifiers.contains(KeyModifiers::CONTROL) => {
                    return Ok(());
                }
                _ => {}
            }
            let action = session.handle_event(&event)?;
            // Esc on a panel row's details only goes back; the session tells the two apart.
            if action == Action::Quit {
                return Ok(());
            }
            status = describe(key, action);
        } else {
            session.handle_event(&event)?;
        }
    }
}

fn screen_at(position: usize) -> Screen {
    SCREENS.get(position).copied().unwrap_or(Screen::Checks)
}

fn help(screen: Screen) -> String {
    format!(
        "preview of `{}`: tab or left/right switch screens, Esc or q quits",
        samples::name(screen)
    )
}

fn describe(key: KeyEvent, action: Action) -> String {
    format!(
        "key {} returns {} (kind {}, index {})",
        key.code,
        action.name(),
        action.kind(),
        action.index()
    )
}
