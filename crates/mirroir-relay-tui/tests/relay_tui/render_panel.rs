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
// ABOUTME: Rendering tests of the live panel: rows, requests with their codes, allowed clients, selection.
// ABOUTME: At 80x24 and 60x16, with the three listening states and the empty lists.

use mirroir_relay_tui::samples::{self, CHATGPT_CODE, CLAUDE_CODE, MCP_URL, NOW};
use mirroir_relay_tui::state::{Listening, Screen, State};
use ratatui::crossterm::event::KeyCode;

use crate::common::{SIZES, TRUECOLOR, TestResult, drawn, press, screen_text};

fn panel() -> State {
    samples::sample(Screen::Panel, NOW)
}

#[test]
fn panel_shows_rows_requests_codes_and_allowed_clients() -> TestResult {
    for (width, height) in SIZES {
        let text = screen_text(&drawn(panel(), width, height, TRUECOLOR)?);
        for wanted in [
            "iPhone",
            "● connected",
            "relay.mirroir.dev",
            "renews in 61 days",
            "Asking for access",
            CLAUDE_CODE,
            CHATGPT_CODE,
            "▶ Claude",
            "Allowed",
            "since Dec 16",
        ] {
            assert!(
                text.contains(wanted),
                "{width}x{height} lacks `{wanted}`:\n{text}"
            );
        }
    }
    Ok(())
}

#[test]
fn panel_title_names_the_host_cut_in_a_narrow_window() -> TestResult {
    let wide = screen_text(&drawn(panel(), 80, 24, TRUECOLOR)?);
    assert!(
        wide.lines()
            .next()
            .is_some_and(|top| top.contains("4sesembvkosw6o3t.relay.mirroir.dev")),
        "{wide}"
    );
    let narrow = screen_text(&drawn(panel(), 60, 16, TRUECOLOR)?);
    assert!(
        narrow
            .lines()
            .next()
            .is_some_and(|top| top.contains("4sesembvkosw6o3t.relay") && top.contains('…')),
        "{narrow}"
    );
    Ok(())
}

#[test]
fn panel_keys_shorten_in_a_narrow_window() -> TestResult {
    let wide = screen_text(&drawn(panel(), 80, 24, TRUECOLOR)?);
    assert!(
        wide.contains("↑↓ select   enter details   x refuse   c copy connector address   q quit"),
        "{wide}"
    );
    let narrow = screen_text(&drawn(panel(), 60, 16, TRUECOLOR)?);
    assert!(
        narrow.contains("↑↓ select   enter open   x refuse   c copy   q quit"),
        "{narrow}"
    );
    Ok(())
}

#[test]
fn a_note_wider_than_the_window_ends_with_an_ellipsis() -> TestResult {
    let mut state = panel();
    if let Some(rows) = state.panel.as_mut() {
        rows.phone.note = Some("word ".repeat(30));
    }
    let text = screen_text(&drawn(state, 80, 24, TRUECOLOR)?);
    let row = text.lines().find(|line| line.contains("iPhone"));
    assert!(row.is_some_and(|line| line.contains('…')), "{text}");
    Ok(())
}

#[test]
fn panel_shows_each_listening_state() -> TestResult {
    for (listening, wanted) in [
        (Listening::On, "Listening for requests"),
        (Listening::Busy, "Busy: `auth approve` is listening"),
        (Listening::NoServe, "Not listening: mirroir is not running"),
    ] {
        let mut state = panel();
        if let Some(rows) = state.panel.as_mut() {
            rows.listening = listening;
        }
        let text = screen_text(&drawn(state, 80, 24, TRUECOLOR)?);
        assert!(text.contains(wanted), "{listening:?}:\n{text}");
        assert!(!text.contains("left"), "{listening:?}:\n{text}");
    }
    Ok(())
}

#[test]
fn panel_with_empty_lists_says_so_and_drops_their_keys() -> TestResult {
    let mut state = panel();
    state.pending.clear();
    state.allowed.clear();
    let text = screen_text(&drawn(state, 80, 24, TRUECOLOR)?);
    assert!(text.contains("Nobody is asking."), "{text}");
    assert!(text.contains("No client has access."), "{text}");
    assert!(
        !text.contains("x refuse") && !text.contains("d remove"),
        "{text}"
    );
    Ok(())
}

#[test]
fn selection_moves_the_pointer_to_an_allowed_client() -> TestResult {
    for (width, height) in SIZES {
        let mut session = drawn(panel(), width, height, TRUECOLOR)?;
        for _ in 0..3 {
            session.handle_key(press(KeyCode::Down))?;
        }
        let text = screen_text(&session);
        assert!(
            text.contains("▶ Claude            claude.ai           since Dec 3"),
            "{width}x{height}:\n{text}"
        );
        assert!(
            !text.contains("▶ Claude            claude.ai           2 s ago"),
            "{width}x{height}:\n{text}"
        );
    }
    Ok(())
}

#[test]
fn panel_shows_the_whole_connector_address_on_its_own_row() -> TestResult {
    for (width, height) in SIZES {
        let text = screen_text(&drawn(panel(), width, height, TRUECOLOR)?);
        assert!(
            text.lines().any(|row| row.contains("Connector")),
            "{width}x{height}:\n{text}"
        );
        assert!(text.contains(MCP_URL), "{width}x{height}:\n{text}");
    }
    Ok(())
}

#[test]
fn a_long_request_code_is_never_cut() -> TestResult {
    let code = "ABCD-EFGH-IJKL-MNOP";
    for screen in [Screen::Panel, Screen::Connect] {
        let mut state = samples::sample(screen, NOW);
        state.pending = samples::pending();
        if let Some(first) = state.pending.first_mut() {
            code.clone_into(&mut first.code);
        }
        for (width, height) in SIZES {
            let text = screen_text(&drawn(state.clone(), width, height, TRUECOLOR)?);
            assert!(text.contains(code), "{screen:?} {width}x{height}:\n{text}");
        }
    }
    Ok(())
}
