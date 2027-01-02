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
// ABOUTME: Session: the last snapshot drawn, the selection and the terminal, turning events into Actions.
// ABOUTME: Generic over the ratatui backend, so the tests drive it on a TestBackend.

//! One open terminal app over any ratatui backend.

use std::error::Error as StdError;
use std::time::{SystemTime, UNIX_EPOCH};

use ratatui::Terminal;
use ratatui::backend::Backend;
use ratatui::crossterm::event::{Event, KeyEvent};

use crate::error::{Result, TuiError};
use crate::keys::{Action, CopyTarget, Intent, map_details_key, map_key};
use crate::screens::checks::{fixable_rows, selected_row};
use crate::screens::panel::{Selected, follow, row_count, row_key, selected};
use crate::screens::{self, View};
use crate::state::{Screen, State};
use crate::theme::Theme;

/// The key that leaves the app, where it is one of the keys on show.
const QUIT_KEY: u32 = 'q' as u32;
/// The key that copies a link on show.
const COPY_KEY: u32 = 'c' as u32;

/// Seconds since the Unix epoch, by the system clock (0 if the clock is before 1970).
#[must_use]
pub fn system_clock() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_secs())
}

/// Wraps a backend's error.
fn backend_error<E: StdError + Send + Sync + 'static>(source: E) -> TuiError {
    TuiError::Backend {
        source: Box::new(source),
    }
}

/// One open terminal app: what it drew last and where the selection stands.
pub struct Session<B: Backend> {
    terminal: Terminal<B>,
    theme: Theme,
    clock: fn() -> u64,
    state: Option<State>,
    selection: Option<usize>,
    details: bool,
    too_small: bool,
}

impl<B> Session<B>
where
    B: Backend,
    B::Error: StdError + Send + Sync + 'static,
{
    /// A session drawing on `backend` with `theme`, reading the time from `clock`.
    ///
    /// # Errors
    /// [`TuiError::Backend`] when the backend cannot report its size.
    pub fn new(backend: B, theme: Theme, clock: fn() -> u64) -> Result<Self> {
        let terminal = Terminal::new(backend).map_err(backend_error)?;
        Ok(Self {
            terminal,
            theme,
            clock,
            state: None,
            selection: Some(0),
            details: false,
            too_small: false,
        })
    }

    /// Parses a JSON snapshot and draws it.
    ///
    /// # Errors
    /// [`TuiError::BadState`] for a snapshot that does not parse; [`TuiError::Backend`] when drawing fails.
    pub fn draw_json(&mut self, json: &str) -> Result<()> {
        self.draw(State::from_json(json)?)
    }

    /// Draws a snapshot. A new screen resets the selection. On the same screen the panel's
    /// selection follows its row (see [`follow`]), and with no row selected the first request
    /// to arrive is selected; other screens keep the selection in range. Open details close
    /// when their row is gone, so they never show another one.
    ///
    /// # Errors
    /// [`TuiError::Backend`] when drawing fails.
    pub fn draw(&mut self, state: State) -> Result<()> {
        let last = self
            .state
            .as_ref()
            .filter(|last| last.screen == state.screen);
        let opened = last
            .filter(|_| self.details)
            .and_then(|last| row_key(last, self.selection?));
        self.details = opened.is_some_and(|key| key.is_in(&state));
        self.selection = match (last, self.selection) {
            (None, _) => Some(0),
            (Some(_), None) => (!state.pending.is_empty()).then_some(0),
            (Some(last), Some(selection)) => {
                let key = (state.screen == Screen::Panel)
                    .then(|| row_key(last, selection))
                    .flatten();
                key.map_or_else(
                    || Some(selection.min(selectable(&state).saturating_sub(1))),
                    |key| follow(&state, &key, selection),
                )
            }
        };
        self.state = Some(state);
        self.redraw()
    }

    /// Draws the last snapshot again (after a resize or a selection move).
    ///
    /// # Errors
    /// [`TuiError::Backend`] when drawing fails.
    pub fn redraw(&mut self) -> Result<()> {
        let Some(state) = &self.state else {
            return Ok(());
        };
        let view = View {
            state,
            theme: self.theme,
            selection: self.selection,
            details: self.details,
            now: (self.clock)(),
        };
        let mut too_small = false;
        self.terminal
            .draw(|frame| {
                too_small = screens::is_too_small(frame.area());
                screens::render(frame, &view);
            })
            .map_err(backend_error)?;
        self.too_small = too_small;
        Ok(())
    }

    /// Turns a terminal event into an action: a resize redraws and returns none.
    ///
    /// # Errors
    /// [`TuiError::Backend`] when the redraw fails.
    pub fn handle_event(&mut self, event: &Event) -> Result<Action> {
        match event {
            Event::Key(key) => self.handle_key(*key),
            Event::Resize(..) => {
                self.terminal.autoresize().map_err(backend_error)?;
                self.redraw()?;
                Ok(Action::None)
            }
            _ => Ok(Action::None),
        }
    }

    /// Turns a key press into an action, applying the selection; a selection move redraws.
    ///
    /// # Errors
    /// [`TuiError::Backend`] when the redraw after a selection move fails.
    pub fn handle_key(&mut self, key: KeyEvent) -> Result<Action> {
        let screen = self
            .state
            .as_ref()
            .map_or(Screen::Start, |state| state.screen);
        let intent = if self.details && !self.too_small {
            map_details_key(key)
        } else {
            map_key(key, screen)
        };
        if self.state.is_none() || self.too_small {
            return Ok(match intent {
                Intent::Quit => Action::Quit,
                Intent::Key(code) if code == QUIT_KEY => Action::Quit,
                Intent::ConfirmNo => Action::ConfirmNo,
                _ => Action::None,
            });
        }
        match intent {
            Intent::Up => self.move_selection(false),
            Intent::Down => self.move_selection(true),
            Intent::Details => self.open_details(|_| true),
            // On the panel `d` opens the client's details; only there does it remove.
            Intent::Remove if !self.details => {
                self.open_details(|row| matches!(row, Selected::Allowed(_)))
            }
            Intent::Back => {
                self.details = false;
                self.redraw()?;
                Ok(Action::None)
            }
            other => Ok(self.resolve(other)),
        }
    }

    fn move_selection(&mut self, down: bool) -> Result<Action> {
        let count = self.state.as_ref().map_or(0, selectable);
        let next = Some(match self.selection {
            None => 0,
            Some(selection) if down => (selection + 1).min(count.saturating_sub(1)),
            Some(selection) => selection.saturating_sub(1),
        });
        if next != self.selection {
            self.selection = next;
            self.redraw()?;
        }
        Ok(Action::None)
    }

    /// Opens the details of the selected row when there is one and `wanted` accepts it.
    fn open_details(&mut self, wanted: impl Fn(Selected) -> bool) -> Result<Action> {
        let row = self
            .state
            .as_ref()
            .and_then(|state| selected(state, self.selection?));
        if row.is_some_and(wanted) {
            self.details = true;
            self.redraw()?;
        }
        Ok(Action::None)
    }

    fn resolve(&self, intent: Intent) -> Action {
        let Some(state) = &self.state else {
            return Action::None;
        };
        let row = |value: usize| u32::try_from(value).unwrap_or(u32::MAX);
        let panel_row = self
            .selection
            .and_then(|selection| selected(state, selection));
        match intent {
            Intent::Nothing | Intent::Up | Intent::Down | Intent::Details | Intent::Back => {
                Action::None
            }
            Intent::Quit => Action::Quit,
            Intent::Key(code) => self.resolve_key(state, code),
            Intent::Recheck => Action::Recheck,
            Intent::OpenFix => self
                .selection
                .and_then(|selection| selected_row(&state.checks, selection))
                .map_or(Action::None, |found| Action::OpenFix(row(found))),
            Intent::OpenPairPage => Action::OpenPairPage,
            Intent::ConfirmYes => {
                let now = (self.clock)();
                if state
                    .confirm
                    .as_ref()
                    .is_some_and(|confirm| confirm.expires_at > now)
                {
                    Action::ConfirmYes
                } else {
                    Action::ConfirmNo
                }
            }
            Intent::ConfirmNo => Action::ConfirmNo,
            Intent::AcceptTerms => Action::AcceptTerms,
            Intent::OpenTerms => Action::OpenTerms,
            Intent::Refuse => match panel_row {
                Some(Selected::Pending(found)) => Action::Refuse(row(found)),
                _ => Action::None,
            },
            Intent::Remove => match panel_row {
                Some(Selected::Allowed(found)) => Action::Remove(row(found)),
                _ => Action::None,
            },
            Intent::Copy(target) => {
                if self.copy_text(target).is_some() {
                    Action::Copy(target)
                } else {
                    Action::None
                }
            }
        }
    }

    /// A key of the guests screens: `q` leaves only where it is one of the keys on show, and `c`
    /// copies only a link on show. Anywhere else both are letters of a name.
    fn resolve_key(&self, state: &State, code: u32) -> Action {
        let shown = state
            .guests
            .as_ref()
            .is_some_and(|guests| guests.keys.iter().any(|hint| hint.key == "q"));
        if code == QUIT_KEY && shown {
            Action::Quit
        } else if code == COPY_KEY && self.copy_text(CopyTarget::Link).is_some() {
            Action::Copy(CopyTarget::Link)
        } else {
            Action::Key(code)
        }
    }

    /// The value a copy target names in the last snapshot.
    #[must_use]
    pub fn copy_text(&self, target: CopyTarget) -> Option<&str> {
        let state = self.state.as_ref()?;
        match target {
            CopyTarget::Code => state
                .pair
                .as_ref()
                .filter(|pair| pair.approved_by.is_none())
                .map(|pair| pair.code.as_str()),
            CopyTarget::McpUrl => state.mcp_url.as_deref(),
            CopyTarget::Link => state.guests.as_ref()?.link.as_deref(),
        }
    }

    /// The last snapshot drawn.
    #[must_use]
    pub const fn state(&self) -> Option<&State> {
        self.state.as_ref()
    }

    /// The selected row of the screen's list; `None` when no row is selected.
    #[must_use]
    pub const fn selection(&self) -> Option<usize> {
        self.selection
    }

    /// Whether the last frame was the "make this window larger" screen.
    #[must_use]
    pub const fn is_too_small(&self) -> bool {
        self.too_small
    }

    /// The backend, to read what was drawn.
    #[must_use]
    pub const fn backend(&self) -> &B {
        self.terminal.backend()
    }

    /// The backend, to resize a test backend.
    pub const fn backend_mut(&mut self) -> &mut B {
        self.terminal.backend_mut()
    }
}

/// The number of rows the selection runs over on a snapshot's screen.
fn selectable(state: &State) -> usize {
    match state.screen {
        Screen::Checks | Screen::Start => fixable_rows(&state.checks).len(),
        Screen::Panel => row_count(state),
        _ => 0,
    }
}
