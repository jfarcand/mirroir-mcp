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
// ABOUTME: Helpers the tests share: a session on a TestBackend, the drawn text by row, key events.
// ABOUTME: Every helper returns Result or a value, so the tests propagate failures with `?`.

use std::error::Error;

use mirroir_relay_tui::samples;
use mirroir_relay_tui::session::Session;
use mirroir_relay_tui::state::State;
use mirroir_relay_tui::theme::{ColorMode, GlyphSet, Theme};
use ratatui::backend::TestBackend;
use ratatui::buffer::{Buffer, Cell};
use ratatui::crossterm::event::{KeyCode, KeyEvent, KeyModifiers};

/// What every test returns.
pub type TestResult = Result<(), Box<dyn Error>>;

/// The theme most tests draw with.
pub const TRUECOLOR: Theme = Theme::new(ColorMode::TrueColor, GlyphSet::Unicode);

/// The sizes every frame is drawn at: the usual terminal and the smallest the app accepts.
pub const SIZES: [(u16, u16); 2] = [(80, 24), (60, 16)];

/// The fixed clock of the tests.
pub const fn clock() -> u64 {
    samples::NOW
}

/// A session of `width` x `height` that has drawn `state`.
pub fn drawn(
    state: State,
    width: u16,
    height: u16,
    theme: Theme,
) -> Result<Session<TestBackend>, Box<dyn Error>> {
    let mut session = Session::new(TestBackend::new(width, height), theme, clock)?;
    session.draw(state)?;
    Ok(session)
}

/// The rows of a buffer as text.
pub fn rows(buffer: &Buffer) -> Vec<String> {
    let area = buffer.area;
    (area.top()..area.bottom())
        .map(|y| {
            (area.left()..area.right())
                .filter_map(|x| buffer.cell((x, y)).map(Cell::symbol))
                .collect()
        })
        .collect()
}

/// The whole drawn screen as one text, rows joined by newlines.
pub fn screen_text(session: &Session<TestBackend>) -> String {
    rows(session.backend().buffer()).join("\n")
}

/// Every cell drawn.
pub fn cells(session: &Session<TestBackend>) -> Vec<Cell> {
    session.backend().buffer().content().to_vec()
}

/// A plain key press.
pub const fn press(code: KeyCode) -> KeyEvent {
    KeyEvent::new(code, KeyModifiers::NONE)
}

/// A key press of a character.
pub const fn key(character: char) -> KeyEvent {
    press(KeyCode::Char(character))
}
