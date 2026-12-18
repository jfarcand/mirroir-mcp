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
// ABOUTME: FFI tests through safe calls only (unsafe stays in ffi.rs): null and bad states, nothing open, tty refusal.
// ABOUTME: exported_symbols.txt must list exactly the functions ffi.rs exports.

use std::collections::BTreeSet;
use std::ffi::{CStr, CString};
use std::io::{IsTerminal, stdin, stdout};

use mirroir_relay_tui::error::{
    CODE_ALREADY_OPEN, CODE_BAD_FLAGS, CODE_BAD_STATE, CODE_DUMB_TERMINAL, CODE_NOT_A_TERMINAL,
    CODE_NOT_OPEN, CODE_NULL_STATE, CODE_OK, CODE_TERMINAL_ERROR, message_for_code,
};
use mirroir_relay_tui::ffi::{
    ABI_VERSION, RawAction, draw_state, mirroir_relay_tui_abi_version, mirroir_relay_tui_close,
    mirroir_relay_tui_error_message, mirroir_relay_tui_next_action, mirroir_relay_tui_open,
    mirroir_relay_tui_restore,
};
use mirroir_relay_tui::keys::KIND_FAILED;
use mirroir_relay_tui::terminal::check_terminal;

use crate::common::TestResult;

/// Draws a C string through the safe half of the ABI's draw.
fn draw(json: &CStr) -> i32 {
    draw_state(Some(json))
}

#[test]
fn a_null_state_is_refused() {
    assert_eq!(draw_state(None), CODE_NULL_STATE);
}

#[test]
fn invalid_states_are_refused_before_the_session_is_looked_up() -> TestResult {
    for json in [
        "",
        "{",
        r#"{"screen": "nowhere"}"#,
        r#"{"screen": "panel", "secret": "x"}"#,
    ] {
        assert_eq!(draw(&CString::new(json)?), CODE_BAD_STATE, "{json}");
    }
    assert_eq!(draw(&CString::new(vec![b'{', 0xff, b'}'])?), CODE_BAD_STATE);
    Ok(())
}

#[test]
fn a_valid_state_with_nothing_open_is_not_open() -> TestResult {
    assert_eq!(
        draw(&CString::new(r#"{"screen": "panel"}"#)?),
        CODE_NOT_OPEN
    );
    Ok(())
}

#[test]
fn next_action_and_close_with_nothing_open() {
    assert_eq!(
        mirroir_relay_tui_next_action(0),
        RawAction {
            kind: KIND_FAILED,
            index: CODE_NOT_OPEN.unsigned_abs()
        }
    );
    assert_eq!(mirroir_relay_tui_close(), CODE_NOT_OPEN);
}

#[test]
fn unknown_open_flags_are_refused() {
    assert_eq!(mirroir_relay_tui_open(1 << 7), CODE_BAD_FLAGS);
}

/// The decision open makes is asserted on every run: stdin that is not a terminal is refused
/// with `NOT_A_TERMINAL`, whatever stdout is. Under CI or an agent stdin or stdout is not a
/// terminal, so the live open is refused too; from an interactive terminal the live open would
/// take that terminal, so only the decision is asserted there.
#[test]
fn open_refuses_without_a_terminal_by_decision_and_live_when_piped() {
    let decision = check_terminal(false, stdout().is_terminal(), Some("xterm"));
    assert_eq!(
        decision.err().map(|error| error.code()),
        Some(CODE_NOT_A_TERMINAL)
    );
    if !(stdin().is_terminal() && stdout().is_terminal()) {
        assert_eq!(mirroir_relay_tui_open(0), CODE_NOT_A_TERMINAL);
        assert_eq!(mirroir_relay_tui_close(), CODE_NOT_OPEN);
    }
}

#[test]
fn restore_is_idempotent_with_nothing_open() {
    mirroir_relay_tui_restore();
    mirroir_relay_tui_restore();
}

#[test]
fn every_code_has_a_static_message() -> TestResult {
    let codes = [
        CODE_OK,
        CODE_NOT_A_TERMINAL,
        CODE_DUMB_TERMINAL,
        CODE_TERMINAL_ERROR,
        CODE_NULL_STATE,
        CODE_BAD_STATE,
        CODE_NOT_OPEN,
        CODE_ALREADY_OPEN,
        CODE_BAD_FLAGS,
    ];
    let mut seen = BTreeSet::new();
    for code in codes.into_iter().chain([-1, 99]) {
        let message = message_for_code(code);
        assert_eq!(mirroir_relay_tui_error_message(code), message.as_ptr());
        let message = message.to_str()?;
        assert_ne!(message, "");
        seen.insert(message.to_owned());
    }
    assert_eq!(seen.len(), codes.len() + 1, "{seen:?}");
    assert_eq!(codes, [0, 1, 2, 3, 4, 5, 6, 7, 8]);
    Ok(())
}

#[test]
fn the_abi_version_is_reported() {
    assert_eq!(mirroir_relay_tui_abi_version(), ABI_VERSION);
}

#[test]
fn exported_symbols_list_exactly_the_ffi_functions() {
    let listed: BTreeSet<String> = include_str!("../../exported_symbols.txt")
        .lines()
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .map(str::to_owned)
        .collect();
    let exported: BTreeSet<String> = include_str!("../../src/ffi.rs")
        .lines()
        .filter_map(|line| line.split_once("extern \"C\" fn ").map(|(_, rest)| rest))
        .filter_map(|rest| rest.split_once('(').map(|(name, _)| format!("_{name}")))
        .collect();
    assert_eq!(exported.len(), 7, "{exported:?}");
    assert_eq!(listed, exported);
}
