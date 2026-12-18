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
// ABOUTME: State tests: a snapshot with every field parses, and an unknown field anywhere is refused.
// ABOUTME: Enum values follow the JSON names of DESIGN section 3; the optional fields default.

use mirroir_relay_tui::error::{CODE_BAD_STATE, TuiError};
use mirroir_relay_tui::state::{Listening, Screen, State, Status, StepStatus};

use crate::common::TestResult;

const FULL: &str = r#"{
  "screen": "panel",
  "version": "0.56.0",
  "rail": [{"label": "This Mac", "status": "done"}, {"label": "Pair", "status": "current"}, {"label": "Start", "status": "todo"}],
  "checks": [{"name": "Screen Recording", "status": "fail", "detail": "not allowed", "fix_hint": "Turn it on", "fix_url": "x-apple.systempreferences:x"},
             {"name": "Accessibility", "status": "ok", "detail": "allowed", "fix_hint": null}],
  "pair": {"uri": "https://relay.mirroir.dev/pair", "code": "WDJB-MJHT", "expires_at": 1797595781, "fingerprint": "SHA256:abc", "notice": "retrying", "approved_by": "ada"},
  "confirm": {"account": "a@b.c", "provider": "GitHub", "host": "relay.mirroir.dev", "expires_at": 1797595320},
  "terms": {"hostname": "x.relay.mirroir.dev", "terms_url": "https://letsencrypt.org/terms"},
  "start": {"agent": {"status": "ok", "detail": "installed"}, "tunnel": {"status": "wait", "detail": "connecting"},
            "certificate": {"status": "info", "detail": "pending", "note": "first issuance"}},
  "mcp_url": "https://x.relay.mirroir.dev/mcp",
  "panel": {"phone": {"status": "ok", "detail": "connected"}, "relay": {"status": "ok", "detail": "online"},
            "certificate": {"status": "fail", "detail": "expired"}, "listening": "no_serve"},
  "pending": [{"client": "Claude", "host": "claude.ai", "age_s": 2, "code": "K7QF-3WNA", "address": "203.0.113.7"}],
  "allowed": [{"id": "g1", "client": "ChatGPT", "host": "chatgpt.com", "since": "Dec 16", "created": "Dec 16, 16:07", "renewed": "Dec 18, 11:42", "ends": "Jan 15, 16:07"}],
  "message": {"kind": "info", "text": "Copied"}
}"#;

#[test]
fn a_snapshot_with_every_field_parses() -> TestResult {
    let state = State::from_json(FULL)?;
    assert_eq!(state.screen, Screen::Panel);
    assert_eq!(
        state
            .rail
            .iter()
            .map(|step| step.status)
            .collect::<Vec<_>>(),
        [StepStatus::Done, StepStatus::Current, StepStatus::Todo]
    );
    assert_eq!(
        state.checks.first().map(|check| check.status),
        Some(Status::Fail)
    );
    assert_eq!(
        state.checks.get(1).and_then(|check| check.fix_url.clone()),
        None
    );
    assert_eq!(state.pair.map(|pair| pair.expires_at), Some(1_797_595_781));
    assert_eq!(
        state.start.and_then(|start| start.certificate.note),
        Some("first issuance".to_owned())
    );
    assert_eq!(
        state.panel.map(|panel| panel.listening),
        Some(Listening::NoServe)
    );
    assert_eq!(state.pending.first().map(|request| request.age_s), Some(2));
    assert_eq!(state.allowed.len(), 1);
    Ok(())
}

#[test]
fn only_the_screen_is_required() -> TestResult {
    let state = State::from_json(r#"{"screen": "connect"}"#)?;
    assert_eq!(state.screen, Screen::Connect);
    assert!(state.rail.is_empty() && state.pending.is_empty() && state.mcp_url.is_none());
    Ok(())
}

fn refused(json: &str) -> bool {
    matches!(State::from_json(json), Err(error @ TuiError::BadState { .. }) if error.code() == CODE_BAD_STATE)
}

#[test]
fn unknown_fields_are_refused_at_every_level() {
    for json in [
        r#"{"screen": "panel", "token": "secret"}"#,
        r#"{"screen": "pair", "pair": {"uri": "u", "code": "c", "expires_at": 1, "fingerprint": "f", "device_code": "d"}}"#,
        r#"{"screen": "panel", "pending": [{"client": "c", "host": "h", "age_s": 1, "code": "k", "address": "a", "id": "g"}]}"#,
        r#"{"screen": "start", "start": {"agent": {"status": "ok", "detail": "d", "x": 1}, "tunnel": {"status": "ok", "detail": "d"}, "certificate": {"status": "ok", "detail": "d"}}}"#,
        r#"{"screen": "checks", "rail": [{"label": "l", "status": "done", "extra": true}]}"#,
        r#"{"screen": "panel", "message": {"kind": "info", "text": "t", "level": 2}}"#,
    ] {
        assert!(refused(json), "{json}");
    }
}

#[test]
fn unknown_values_and_bad_shapes_are_refused() {
    for json in [
        "",
        "not json",
        "{}",
        r#"{"screen": "settings"}"#,
        r#"{"screen": "panel", "panel": {"phone": {"status": "ok", "detail": "d"}, "relay": {"status": "ok", "detail": "d"}, "certificate": {"status": "ok", "detail": "d"}, "listening": "off"}}"#,
        r#"{"screen": "checks", "checks": [{"name": "n", "status": "passed", "detail": "d"}]}"#,
        r#"{"screen": "panel", "pending": [{"client": "c", "host": "h", "age_s": -1, "code": "k", "address": "a"}]}"#,
    ] {
        assert!(refused(json), "{json}");
    }
}
