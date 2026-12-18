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
// ABOUTME: Session tests: selection moves and clamps, screens reset it, keys resolve to rows of the last state.
// ABOUTME: Also resize, the copy targets and the too-small screen, where only quitting works.

use std::error::Error;
use std::io;

use mirroir_relay_tui::app::draw_into;
use mirroir_relay_tui::error::{CODE_BAD_STATE, CODE_NULL_STATE, TuiError};
use mirroir_relay_tui::keys::{Action, CopyTarget};
use mirroir_relay_tui::samples::{self, MCP_URL, NOW, PAIR_CODE};
use mirroir_relay_tui::session::Session;
use mirroir_relay_tui::state::{Pending, Screen, State, Status};
use mirroir_relay_tui::terminal::{finish_copy, osc52};
use ratatui::backend::TestBackend;
use ratatui::crossterm::event::{Event, KeyCode};

use crate::common::{TRUECOLOR, TestResult, clock, drawn, key, press, screen_text};

#[test]
fn refuse_and_remove_act_on_the_selected_row_only() -> TestResult {
    let mut session = drawn(samples::sample(Screen::Panel, NOW), 80, 24, TRUECOLOR)?;
    assert_eq!(session.handle_key(key('x'))?, Action::Refuse(0));
    assert_eq!(remove_selected(&mut session)?, Action::None);
    assert_eq!(session.handle_key(press(KeyCode::Down))?, Action::None);
    assert_eq!(session.handle_key(key('x'))?, Action::Refuse(1));
    session.handle_key(press(KeyCode::Down))?;
    assert_eq!(session.handle_key(key('x'))?, Action::None);
    assert_eq!(remove_selected(&mut session)?, Action::Remove(0));
    session.handle_key(press(KeyCode::Down))?;
    assert_eq!(remove_selected(&mut session)?, Action::Remove(1));
    Ok(())
}

#[test]
fn selection_clamps_at_both_ends() -> TestResult {
    let mut session = drawn(samples::sample(Screen::Panel, NOW), 80, 24, TRUECOLOR)?;
    session.handle_key(press(KeyCode::Up))?;
    assert_eq!(session.selection(), Some(0));
    for _ in 0..10 {
        session.handle_key(press(KeyCode::Down))?;
    }
    assert_eq!(session.selection(), Some(3));
    Ok(())
}

#[test]
fn a_shorter_list_on_the_same_screen_clamps_the_selection() -> TestResult {
    let mut session = drawn(samples::sample(Screen::Panel, NOW), 80, 24, TRUECOLOR)?;
    for _ in 0..3 {
        session.handle_key(press(KeyCode::Down))?;
    }
    let mut shorter = samples::sample(Screen::Panel, NOW);
    shorter.allowed.clear();
    session.draw(shorter)?;
    assert_eq!(session.selection(), Some(1));
    assert_eq!(session.handle_key(key('x'))?, Action::Refuse(1));
    Ok(())
}

#[test]
fn a_new_screen_resets_the_selection() -> TestResult {
    let mut session = drawn(samples::sample(Screen::Panel, NOW), 80, 24, TRUECOLOR)?;
    session.handle_key(press(KeyCode::Down))?;
    session.draw(samples::sample(Screen::Connect, NOW))?;
    session.draw(samples::sample(Screen::Panel, NOW))?;
    assert_eq!(session.selection(), Some(0));
    Ok(())
}

#[test]
fn open_fix_returns_the_row_in_checks() -> TestResult {
    let mut session = drawn(samples::sample(Screen::Start, NOW), 80, 24, TRUECOLOR)?;
    assert_eq!(session.handle_key(key('o'))?, Action::OpenFix(1));
    assert_eq!(session.handle_key(key('r'))?, Action::Recheck);
    let mut no_fix = drawn(samples::sample(Screen::Checks, NOW), 80, 24, TRUECOLOR)?;
    assert_eq!(no_fix.handle_key(key('o'))?, Action::None);
    Ok(())
}

#[test]
fn copy_names_its_target_only_when_the_value_exists() -> TestResult {
    let mut pair = drawn(samples::sample(Screen::Pair, NOW), 80, 24, TRUECOLOR)?;
    assert_eq!(pair.handle_key(key('c'))?, Action::Copy(CopyTarget::Code));
    assert_eq!(pair.copy_text(CopyTarget::Code), Some(PAIR_CODE));
    let mut connect = drawn(samples::sample(Screen::Connect, NOW), 80, 24, TRUECOLOR)?;
    assert_eq!(
        connect.handle_key(key('c'))?,
        Action::Copy(CopyTarget::McpUrl)
    );
    assert_eq!(connect.copy_text(CopyTarget::McpUrl), Some(MCP_URL));
    let mut empty = samples::sample(Screen::Connect, NOW);
    empty.mcp_url = None;
    let mut session = drawn(empty, 80, 24, TRUECOLOR)?;
    assert_eq!(session.handle_key(key('c'))?, Action::None);
    Ok(())
}

#[test]
fn confirm_resolves_yes_and_no() -> TestResult {
    let mut session = drawn(samples::sample(Screen::Confirm, NOW), 80, 24, TRUECOLOR)?;
    assert_eq!(
        session.handle_key(press(KeyCode::Enter))?,
        Action::ConfirmNo
    );
    assert_eq!(session.handle_key(key('y'))?, Action::ConfirmYes);
    Ok(())
}

#[test]
fn a_too_small_window_only_quits() -> TestResult {
    let mut session = drawn(samples::sample(Screen::Panel, NOW), 40, 10, TRUECOLOR)?;
    assert!(session.is_too_small());
    assert_eq!(session.handle_key(key('x'))?, Action::None);
    assert_eq!(session.handle_key(key('q'))?, Action::Quit);
    let mut confirm = drawn(samples::sample(Screen::Confirm, NOW), 40, 10, TRUECOLOR)?;
    assert_eq!(confirm.handle_key(key('y'))?, Action::None);
    assert_eq!(confirm.handle_key(press(KeyCode::Esc))?, Action::ConfirmNo);
    Ok(())
}

#[test]
fn a_resize_redraws_the_last_state_and_returns_none() -> TestResult {
    let mut session = drawn(samples::sample(Screen::Panel, NOW), 40, 10, TRUECOLOR)?;
    assert!(screen_text(&session).contains("Make this window larger"));
    session.backend_mut().resize(80, 24);
    assert_eq!(session.handle_event(&Event::Resize(80, 24))?, Action::None);
    assert!(!session.is_too_small());
    assert!(screen_text(&session).contains("Asking for access"));
    Ok(())
}

#[test]
fn keys_before_any_state_only_quit() -> TestResult {
    let mut session = Session::new(TestBackend::new(80, 24), TRUECOLOR, clock)?;
    assert_eq!(session.handle_key(key('x'))?, Action::None);
    assert_eq!(session.handle_key(key('q'))?, Action::Quit);
    assert!(session.state().is_none());
    Ok(())
}

#[test]
fn down_then_o_opens_the_second_fixable_check() -> TestResult {
    let mut state = samples::sample(Screen::Start, NOW);
    if let Some(first) = state.checks.first_mut() {
        first.status = Status::Fail;
        first.fix_url = Some("x-apple.systempreferences:accessibility".to_owned());
    }
    let mut session = drawn(state, 80, 24, TRUECOLOR)?;
    assert_eq!(session.handle_key(key('o'))?, Action::OpenFix(0));
    session.handle_key(press(KeyCode::Down))?;
    assert_eq!(session.handle_key(key('o'))?, Action::OpenFix(1));
    assert!(screen_text(&session).contains("o open   ↑↓ select"));
    Ok(())
}

#[test]
fn a_copy_over_ssh_writes_osc52_and_returns_none() -> TestResult {
    let session = drawn(samples::sample(Screen::Connect, NOW), 80, 24, TRUECOLOR)?;
    let mut written = Vec::new();
    let action = finish_copy(
        &session,
        Action::Copy(CopyTarget::McpUrl),
        true,
        &mut written,
    )?;
    assert_eq!(action, Action::None);
    assert_eq!(String::from_utf8(written)?, osc52(MCP_URL));
    Ok(())
}

#[test]
fn a_copy_on_this_mac_goes_to_swift_and_writes_nothing() -> TestResult {
    let session = drawn(samples::sample(Screen::Pair, NOW), 80, 24, TRUECOLOR)?;
    let mut written = Vec::new();
    let action = finish_copy(
        &session,
        Action::Copy(CopyTarget::Code),
        false,
        &mut written,
    )?;
    assert_eq!(action, Action::Copy(CopyTarget::Code));
    assert_eq!(written.len(), 0);
    assert_eq!(
        finish_copy(&session, Action::Refuse(0), true, &mut written)?,
        Action::Refuse(0)
    );
    assert_eq!(written.len(), 0);
    Ok(())
}

/// What `d` then `d` on its details returns for the selected row, back on the panel after.
fn remove_selected(session: &mut Session<TestBackend>) -> Result<Action, Box<dyn Error>> {
    assert_eq!(session.handle_key(key('d'))?, Action::None);
    let action = session.handle_key(key('d'))?;
    session.handle_key(press(KeyCode::Esc))?;
    Ok(action)
}

#[test]
fn enter_opens_the_details_and_esc_goes_back() -> TestResult {
    let mut session = drawn(samples::sample(Screen::Panel, NOW), 80, 24, TRUECOLOR)?;
    assert_eq!(session.handle_key(press(KeyCode::Enter))?, Action::None);
    let request = screen_text(&session);
    for wanted in [
        "203.0.113.7",
        "claude.ai",
        "K7QF-3WNA",
        "x refuse   esc back",
    ] {
        assert!(request.contains(wanted), "{wanted}:\n{request}");
    }
    assert_eq!(session.handle_key(press(KeyCode::Down))?, Action::None);
    assert_eq!(session.handle_key(key('x'))?, Action::Refuse(0));
    assert_eq!(session.handle_key(press(KeyCode::Esc))?, Action::None);
    assert!(screen_text(&session).contains("Asking for access"));
    assert_eq!(session.handle_key(press(KeyCode::Esc))?, Action::Quit);
    Ok(())
}

#[test]
fn access_is_removed_only_from_the_details() -> TestResult {
    let mut state = samples::sample(Screen::Panel, NOW);
    state.pending.clear();
    let mut session = drawn(state.clone(), 80, 24, TRUECOLOR)?;
    assert_eq!(session.handle_key(key('d'))?, Action::None);
    let text = screen_text(&session);
    for wanted in [
        "Dec 16, 16:07",
        "Dec 18, 11:42",
        "Jan 15, 16:07",
        "d remove access   esc back",
    ] {
        assert!(text.contains(wanted), "{wanted}:\n{text}");
    }
    session.draw(state)?;
    assert_eq!(session.handle_key(key('d'))?, Action::Remove(0));
    Ok(())
}

#[test]
fn details_close_when_their_client_is_gone() -> TestResult {
    let mut state = samples::sample(Screen::Panel, NOW);
    state.pending.clear();
    let mut session = drawn(state.clone(), 80, 24, TRUECOLOR)?;
    session.handle_key(press(KeyCode::Enter))?;
    state.allowed.remove(0);
    session.draw(state)?;
    assert!(screen_text(&session).contains("Asking for access"));
    assert_eq!(
        session.handle_key(key('d'))?,
        Action::None,
        "another client is selected now"
    );
    Ok(())
}

/// The panel sample with `codes` as its requests, each named after its code.
fn panel_with_requests(codes: &[&str]) -> State {
    let mut state = samples::sample(Screen::Panel, NOW);
    state.pending = codes
        .iter()
        .map(|code| Pending {
            client: format!("Client {code}"),
            host: "example.com".to_owned(),
            age_s: 1,
            code: (*code).to_owned(),
            address: "203.0.113.7".to_owned(),
        })
        .collect();
    state
}

#[test]
fn the_selection_follows_its_request_when_another_arrives_first() -> TestResult {
    let mut session = drawn(panel_with_requests(&["AAAA", "BBBB"]), 80, 24, TRUECOLOR)?;
    session.handle_key(press(KeyCode::Down))?;
    session.draw(panel_with_requests(&["CCCC", "AAAA", "BBBB"]))?;
    assert_eq!(session.handle_key(key('x'))?, Action::Refuse(2));
    Ok(())
}

#[test]
fn the_selection_follows_its_allowed_client_when_the_list_changes() -> TestResult {
    let mut session = drawn(samples::sample(Screen::Panel, NOW), 80, 24, TRUECOLOR)?;
    for _ in 0..3 {
        session.handle_key(press(KeyCode::Down))?;
    }
    assert_eq!(remove_selected(&mut session)?, Action::Remove(1));
    let mut reordered = samples::sample(Screen::Panel, NOW);
    reordered.allowed.reverse();
    session.draw(reordered)?;
    assert_eq!(remove_selected(&mut session)?, Action::Remove(0));
    Ok(())
}

#[test]
fn the_selection_stays_on_the_second_of_two_clients_that_read_the_same() -> TestResult {
    let mut state = samples::sample(Screen::Panel, NOW);
    state.pending.clear();
    for (client, id) in state.allowed.iter_mut().zip(["first", "second"]) {
        id.clone_into(&mut client.id);
        "Claude".clone_into(&mut client.client);
        "claude.ai".clone_into(&mut client.host);
        "Dec 16".clone_into(&mut client.since);
    }
    let mut session = drawn(state.clone(), 80, 24, TRUECOLOR)?;
    session.handle_key(press(KeyCode::Down))?;
    session.draw(state)?;
    assert_eq!(remove_selected(&mut session)?, Action::Remove(1));
    Ok(())
}

#[test]
fn a_vanished_client_goes_to_its_nearest_when_the_requests_change_too() -> TestResult {
    let mut session = drawn(samples::sample(Screen::Panel, NOW), 80, 24, TRUECOLOR)?;
    for _ in 0..2 {
        session.handle_key(press(KeyCode::Down))?;
    }
    assert_eq!(remove_selected(&mut session)?, Action::Remove(0));
    let mut next = samples::sample(Screen::Panel, NOW);
    next.pending.clear();
    next.allowed.remove(0);
    session.draw(next)?;
    assert_eq!(remove_selected(&mut session)?, Action::Remove(0));
    Ok(())
}

#[test]
fn a_vanished_request_clamps_within_the_requests() -> TestResult {
    let mut session = drawn(panel_with_requests(&["AAAA", "BBBB"]), 80, 24, TRUECOLOR)?;
    session.handle_key(press(KeyCode::Down))?;
    session.draw(panel_with_requests(&["AAAA"]))?;
    assert_eq!(remove_selected(&mut session)?, Action::None);
    assert_eq!(session.handle_key(key('x'))?, Action::Refuse(0));
    Ok(())
}

#[test]
fn the_last_request_vanishing_selects_no_allowed_client() -> TestResult {
    let mut session = drawn(panel_with_requests(&["AAAA"]), 80, 24, TRUECOLOR)?;
    session.draw(panel_with_requests(&[]))?;
    assert_eq!(remove_selected(&mut session)?, Action::None);
    assert!(
        !screen_text(&session).contains('▶'),
        "{}",
        screen_text(&session)
    );
    session.handle_key(press(KeyCode::Down))?;
    assert_eq!(remove_selected(&mut session)?, Action::Remove(0));
    Ok(())
}

#[test]
fn a_request_arriving_after_none_was_left_is_selected() -> TestResult {
    let mut state = panel_with_requests(&["AAAA"]);
    state.allowed.clear();
    let mut session = drawn(state.clone(), 80, 24, TRUECOLOR)?;
    state.pending.clear();
    session.draw(state.clone())?;
    assert_eq!(session.selection(), None);
    session.draw(panel_with_requests(&["BBBB"]))?;
    assert_eq!(session.handle_key(key('x'))?, Action::Refuse(0));
    assert!(
        screen_text(&session).contains("▶ Client BBBB"),
        "{}",
        screen_text(&session)
    );
    Ok(())
}

#[test]
fn yes_needs_a_confirm_that_has_not_expired() -> TestResult {
    let mut missing = samples::sample(Screen::Confirm, NOW);
    missing.confirm = None;
    let mut session = drawn(missing, 80, 24, TRUECOLOR)?;
    assert_eq!(session.handle_key(key('y'))?, Action::ConfirmNo);
    for (expires_at, wanted) in [
        (NOW - 1, Action::ConfirmNo),
        (NOW, Action::ConfirmNo),
        (NOW + 1, Action::ConfirmYes),
    ] {
        let mut state = samples::sample(Screen::Confirm, NOW);
        if let Some(confirm) = state.confirm.as_mut() {
            confirm.expires_at = expires_at;
        }
        let mut session = drawn(state, 80, 24, TRUECOLOR)?;
        assert_eq!(session.handle_key(key('y'))?, wanted, "{expires_at}");
    }
    Ok(())
}

#[test]
fn a_bad_snapshot_keeps_the_last_state_and_frame() -> TestResult {
    let mut session = drawn(samples::sample(Screen::Panel, NOW), 80, 24, TRUECOLOR)?;
    let before = screen_text(&session);
    assert!(session.draw_json(r#"{"screen": "nowhere"}"#).is_err());
    assert_eq!(session.state(), Some(&samples::sample(Screen::Panel, NOW)));
    assert_eq!(screen_text(&session), before);
    Ok(())
}

#[test]
fn a_refused_snapshot_keeps_the_open_session_and_its_frame() -> TestResult {
    let mut slot = Some(drawn(
        samples::sample(Screen::Panel, NOW),
        80,
        24,
        TRUECOLOR,
    )?);
    let before = slot.as_ref().map(screen_text);
    let refused: [(Option<&[u8]>, i32); 3] = [
        (None, CODE_NULL_STATE),
        (Some(&[b'{', 0xff, b'}']), CODE_BAD_STATE),
        (Some(br#"{"screen": "nowhere"}"#), CODE_BAD_STATE),
    ];
    for (json, code) in refused {
        let result = draw_into(&mut slot, json);
        assert_eq!(result.err().map(|error| error.code()), Some(code));
        assert!(slot.is_some(), "{code}");
        assert_eq!(slot.as_ref().map(screen_text), before, "{code}");
    }
    draw_into(&mut slot, Some(br#"{"screen": "connect"}"#))?;
    assert_eq!(
        slot.as_ref()
            .and_then(Session::state)
            .map(|state| state.screen),
        Some(Screen::Connect)
    );
    Ok(())
}

#[test]
fn only_terminal_and_backend_errors_end_the_session() -> TestResult {
    let bytes = vec![0xff_u8];
    let utf8 = str::from_utf8(&bytes).err().ok_or("0xff decoded")?;
    let json = serde_json::from_str::<State>("{")
        .err()
        .ok_or("`{` parsed")?;
    let keeps = [
        TuiError::NullState,
        TuiError::StateNotUtf8 { source: utf8 },
        TuiError::BadState { source: json },
        TuiError::NotOpen,
    ];
    for error in &keeps {
        assert!(!error.ends_session(), "{error:?}");
    }
    let ends = [
        TuiError::Terminal {
            operation: "draw",
            source: io::Error::other("gone"),
        },
        TuiError::Backend {
            source: Box::new(io::Error::other("gone")),
        },
    ];
    for error in &ends {
        assert!(error.ends_session(), "{error:?}");
    }
    Ok(())
}
