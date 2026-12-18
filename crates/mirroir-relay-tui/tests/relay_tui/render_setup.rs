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
// ABOUTME: Rendering tests of the setup frames (This Mac, Pair, Confirm, Terms, Start, Connect).
// ABOUTME: TestBackend buffers at 80x24 and 60x16, plus the "make this window larger" screen below 60x16.

use mirroir_relay_tui::samples::{
    self, CLAUDE_CODE, HOST, MCP_URL, NOW, PAIR_CODE, SCREENS, TERMS_URL,
};
use mirroir_relay_tui::state::{Check, MessageKind, Screen, Status};
use ratatui::crossterm::event::KeyCode;

use crate::common::{SIZES, TRUECOLOR, TestResult, drawn, press, rows, screen_text};

/// Draws a sample at every size and checks that each text appears whole.
fn assert_shows(screen: Screen, texts: &[&str]) -> TestResult {
    for (width, height) in SIZES {
        let session = drawn(samples::sample(screen, NOW), width, height, TRUECOLOR)?;
        let text = screen_text(&session);
        for wanted in texts {
            assert!(
                text.contains(wanted),
                "{width}x{height} {screen:?} lacks `{wanted}`:\n{text}"
            );
        }
    }
    Ok(())
}

#[test]
fn checks_frame_shows_the_checks_and_its_keys() -> TestResult {
    assert_shows(
        Screen::Checks,
        &[
            "mirroir setup",
            "0.56.0",
            "mirroir-mcp",
            "iPhone Mirroring",
            "r check again",
        ],
    )
}

#[test]
fn checks_frame_at_80x24_shows_the_rail() -> TestResult {
    let session = drawn(samples::sample(Screen::Checks, NOW), 80, 24, TRUECOLOR)?;
    let text = screen_text(&session);
    for step in [
        "● This Mac",
        "○ Pair",
        "○ Certificate",
        "○ Start",
        "○ Connect",
    ] {
        assert!(text.contains(step), "lacks `{step}`:\n{text}");
    }
    Ok(())
}

#[test]
fn narrow_frame_replaces_the_rail_with_a_step_line() -> TestResult {
    let session = drawn(samples::sample(Screen::Terms, NOW), 60, 16, TRUECOLOR)?;
    let text = screen_text(&session);
    assert!(text.contains("● Certificate   step 3 of 5"), "{text}");
    assert!(!text.contains("○ Connect"), "{text}");
    Ok(())
}

#[test]
fn pair_frame_shows_the_code_in_a_box_with_its_countdown() -> TestResult {
    assert_shows(
        Screen::Pair,
        &[
            "https://relay.mirroir.dev/pair",
            PAIR_CODE,
            "good for 9:41",
            "Key fingerprint",
            "Waiting for you",
        ],
    )?;
    let session = drawn(samples::sample(Screen::Pair, NOW), 80, 24, TRUECOLOR)?;
    let text = screen_text(&session);
    assert!(text.contains(&format!("│  {PAIR_CODE}  │")), "{text}");
    assert!(
        text.contains("enter open the page   c copy the code   esc quit"),
        "{text}"
    );
    Ok(())
}

#[test]
fn an_approved_pairing_no_longer_asks_for_its_code() -> TestResult {
    let mut state = samples::sample(Screen::Pair, NOW);
    if let Some(pair) = state.pair.as_mut() {
        pair.approved_by = Some("ada@example.com".to_owned());
    }
    let text = screen_text(&drawn(state, 80, 24, TRUECOLOR)?);
    assert!(text.contains("Approved by ada@example.com."), "{text}");
    assert!(
        text.contains("Registering this Mac with the relay"),
        "{text}"
    );
    for gone in [
        PAIR_CODE,
        "Waiting for you",
        "open the page",
        "copy the code",
    ] {
        assert!(!text.contains(gone), "still shows `{gone}`:\n{text}");
    }
    Ok(())
}

#[test]
fn pair_frame_shows_a_progress_notice_instead_of_waiting() -> TestResult {
    let mut state = samples::sample(Screen::Pair, NOW);
    if let Some(pair) = state.pair.as_mut() {
        pair.notice = Some("The relay cannot be reached; trying again".to_owned());
    }
    let text = screen_text(&drawn(state, 80, 24, TRUECOLOR)?);
    assert!(text.contains("The relay cannot be reached"), "{text}");
    assert!(!text.contains("Waiting for you"), "{text}");
    Ok(())
}

#[test]
fn confirm_frame_names_the_account_and_only_offers_y_and_n() -> TestResult {
    assert_shows(
        Screen::Confirm,
        &[
            "ada@example.com (GitHub)",
            "Is that you?",
            "y pair this Mac",
            "n cancel",
        ],
    )?;
    let text = screen_text(&drawn(
        samples::sample(Screen::Confirm, NOW),
        80,
        24,
        TRUECOLOR,
    )?);
    assert!(!text.contains("enter"), "{text}");
    Ok(())
}

#[test]
fn terms_frame_shows_the_host_and_the_terms_url_whole() -> TestResult {
    assert_shows(
        Screen::Terms,
        &[HOST, TERMS_URL, "a I accept the terms", "t open the terms"],
    )
}

#[test]
fn start_frame_shows_its_rows_and_the_agent_checks() -> TestResult {
    assert_shows(
        Screen::Start,
        &[
            "Background agent installed",
            "Connected to relay.mirroir.dev",
            "Getting the certificate",
            "Screen Recording",
        ],
    )?;
    let text = screen_text(&drawn(
        samples::sample(Screen::Start, NOW),
        80,
        24,
        TRUECOLOR,
    )?);
    assert!(text.contains("◐ Getting the certificate"), "{text}");
    assert!(text.contains("✗ Screen Recording"), "{text}");
    assert!(
        text.contains("o open   r check again   esc quit (mirroir keeps running)"),
        "{text}"
    );
    Ok(())
}

#[test]
fn connect_frame_shows_the_address_whole() -> TestResult {
    assert_shows(
        Screen::Connect,
        &[MCP_URL, "Add custom connector", "c copy the address"],
    )
}

#[test]
fn connect_frame_lists_a_request_with_its_code() -> TestResult {
    let mut state = samples::sample(Screen::Connect, NOW);
    state.pending = samples::pending();
    for (width, height) in SIZES {
        let text = screen_text(&drawn(state.clone(), width, height, TRUECOLOR)?);
        assert!(text.contains(CLAUDE_CODE), "{width}x{height}:\n{text}");
    }
    Ok(())
}

#[test]
fn a_message_shows_above_the_keys() -> TestResult {
    let mut state = samples::sample(Screen::Pair, NOW);
    state.message = Some(samples::message(
        MessageKind::Error,
        "The relay refused the pairing",
    ));
    for (width, height) in SIZES {
        let session = drawn(state.clone(), width, height, TRUECOLOR)?;
        let lines = rows(session.backend().buffer());
        let above_keys = lines
            .get(usize::from(height) - 2)
            .cloned()
            .unwrap_or_default();
        assert!(
            above_keys.contains("✗ The relay refused the pairing"),
            "{width}x{height}: {above_keys}"
        );
    }
    Ok(())
}

#[test]
fn every_frame_below_60x16_asks_for_a_larger_window() -> TestResult {
    for screen in SCREENS {
        for (width, height) in [(59, 16), (60, 15), (20, 6), (1, 1)] {
            let session = drawn(samples::sample(screen, NOW), width, height, TRUECOLOR)?;
            assert!(session.is_too_small(), "{screen:?} {width}x{height}");
            if width >= 24 {
                let text = screen_text(&session);
                assert!(
                    text.contains("Make this window larger"),
                    "{screen:?} {width}x{height}:\n{text}"
                );
            }
        }
    }
    Ok(())
}

#[test]
fn every_frame_at_60x16_draws_normally() -> TestResult {
    for screen in SCREENS {
        let session = drawn(samples::sample(screen, NOW), 60, 16, TRUECOLOR)?;
        assert!(!session.is_too_small(), "{screen:?}");
        let text = screen_text(&session);
        assert!(text.contains("mirroir"), "{screen:?}:\n{text}");
    }
    Ok(())
}

#[test]
fn confirm_frame_reads_as_the_mockup() -> TestResult {
    assert_shows(
        Screen::Confirm,
        &["The relay says this pairing was approved by"],
    )
}

#[test]
fn a_wrapped_fix_hint_keeps_its_indent() -> TestResult {
    let session = drawn(samples::sample(Screen::Start, NOW), 80, 24, TRUECOLOR)?;
    let lines = rows(session.backend().buffer());
    let column = |wanted: &str| {
        lines.iter().find_map(|row| {
            row.find(wanted)
                .map(|byte| row.get(..byte).map_or(0, |head| head.chars().count()))
        })
    };
    let first = column("Open System Settings");
    let second = column("turn on mirroir-mcp.");
    assert!(first.is_some(), "{lines:#?}");
    assert_eq!(first, second, "{lines:#?}");
    Ok(())
}

#[test]
fn the_selected_check_stays_in_sight_below_wrapped_checks() -> TestResult {
    let mut state = samples::sample(Screen::Start, NOW);
    let long = "a detail long enough to wrap onto a second row at sixty columns";
    state.checks = (0..5)
        .map(|row| Check {
            name: format!("Check {row}"),
            status: Status::Fail,
            detail: long.to_owned(),
            fix_hint: Some(long.to_owned()),
            fix_url: Some(format!("x-apple.systempreferences:{row}")),
        })
        .collect();
    let mut session = drawn(state, 60, 16, TRUECOLOR)?;
    for _ in 0..4 {
        session.handle_key(press(KeyCode::Down))?;
    }
    let text = screen_text(&session);
    assert!(text.contains("Check 4"), "{text}");
    Ok(())
}
