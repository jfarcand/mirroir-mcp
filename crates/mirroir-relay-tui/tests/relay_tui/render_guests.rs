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
// ABOUTME: Draws the guests screens: every line kind, wide and narrow, and what their keys return.
// ABOUTME: A name, a mark, a code and a link are never cut, and a letter typed in a name is never a command.

use mirroir_relay_tui::keys::{
    Action, CopyTarget, KEY_BACKSPACE, KEY_DOWN, KEY_ENTER, KEY_ESC, KEY_UP,
};
use mirroir_relay_tui::samples::{self, NOW};
use mirroir_relay_tui::state::{GuestKey, GuestLine, Guests, Row, Screen, State, Status};
use ratatui::crossterm::event::{KeyCode, KeyEvent, KeyModifiers};

use crate::common::{SIZES, TRUECOLOR, TestResult, drawn, key, press, screen_text};

const LINK: &str =
    "https://k7m2qhxw4tbn6rdf.relay.mirroir.dev/share?t=Zk3vQ8mN1pR7sT5uW9xY2aB4cD6eF0gH";

fn screen(lines: Vec<GuestLine>, keys: &[&str], link: Option<&str>) -> State {
    let mut state = samples::sample(Screen::Guests, NOW);
    state.guests = Some(Guests {
        lines,
        keys: keys
            .iter()
            .map(|name| GuestKey {
                key: (*name).to_owned(),
                label: "does it".to_owned(),
                short: "do".to_owned(),
            })
            .collect(),
        link: link.map(str::to_owned),
    });
    state
}

/// What is drawn inside the frame, its lines joined with nothing between them.
fn joined(text: &str) -> String {
    text.lines()
        .map(|line| line.trim_matches(|edge: char| edge == '│' || edge == ' '))
        .collect()
}

#[test]
fn the_list_is_drawn_as_approved_at_80_columns() -> TestResult {
    let text = screen_text(&drawn(
        samples::sample(Screen::Guests, NOW),
        80,
        24,
        TRUECOLOR,
    )?);
    for wanted in [
        "─ mirroir ─",
        "4sesembvkosw6o3t.relay.mirroir.dev",
        "Guests ───",
        "    Robin     ● watching now     since 13:50            until Dec 31, 18:00",
        "  ▶ Priya     ● waiting for you  opened the link 14:30  until 22:20",
        "1 wrong code, 14:31",
        "↑↓ select   enter open   esc back   q quit",
    ] {
        assert!(text.contains(wanted), "lacks `{wanted}`:\n{text}");
    }
    Ok(())
}

#[test]
fn a_narrow_list_puts_the_times_below_and_cuts_no_name() -> TestResult {
    let long = "Bartholomew Featherstonehaugh-Cholmond";
    let row = GuestLine::Row {
        selected: false,
        status: Status::Ok,
        name: long.to_owned(),
        state: "watching now".to_owned(),
        since: "since 13:50".to_owned(),
        until: "until Dec 31, 18:00".to_owned(),
    };
    for (width, height) in SIZES {
        let text = screen_text(&drawn(
            screen(vec![row.clone()], &[], None),
            width,
            height,
            TRUECOLOR,
        )?);
        for wanted in [long, "watching now", "since 13:50, until Dec 31, 18:00"] {
            assert!(text.contains(wanted), "{width} lacks `{wanted}`:\n{text}");
        }
    }
    Ok(())
}

#[test]
fn the_mark_the_code_and_the_link_are_whole_at_every_size() -> TestResult {
    let step = |text: &str, value: &str| GuestLine::Step {
        text: text.to_owned(),
        value: value.to_owned(),
    };
    let lines = vec![
        step(
            "1. Ask Bartholomew Featherstonehaugh which mark their page shows. It must be",
            "R7",
        ),
        step("2. Then read them this code", "482 719"),
        GuestLine::Value {
            text: LINK.to_owned(),
        },
        GuestLine::Field {
            label: "Now".to_owned(),
            value: "watching since 13:50".to_owned(),
            status: Some(Status::Ok),
            selected: false,
        },
    ];
    for (width, height) in SIZES {
        let text = screen_text(&drawn(
            screen(lines.clone(), &[], None),
            width,
            height,
            TRUECOLOR,
        )?);
        for wanted in ["R7", "482 719", "Now           ● watching since 13:50"] {
            assert!(text.contains(wanted), "{width} lacks `{wanted}`:\n{text}");
        }
        assert!(
            joined(&text).contains(LINK),
            "{width} cuts the link:\n{text}"
        );
    }
    Ok(())
}

#[test]
fn the_selected_person_stays_in_sight() -> TestResult {
    let people = (0..40)
        .map(|place| GuestLine::Row {
            selected: place == 33,
            status: Status::Info,
            name: format!("Guest {place}"),
            state: "not watching".to_owned(),
            since: String::new(),
            until: "until 22:20".to_owned(),
        })
        .collect();
    let text = screen_text(&drawn(screen(people, &[], None), 60, 16, TRUECOLOR)?);
    assert!(text.contains("▶ Guest 33"), "{text}");
    Ok(())
}

#[test]
fn a_notice_and_the_selected_persons_warnings_stay_in_sight() -> TestResult {
    let mut lines = vec![
        GuestLine::Heading {
            text: "Guests".to_owned(),
        },
        GuestLine::Notice {
            status: Status::Fail,
            text:
                "Too many windows and commands use sharing on this Mac. Close some, then try again."
                    .to_owned(),
        },
    ];
    for place in 0..12 {
        lines.push(GuestLine::Row {
            selected: place == 11,
            status: Status::Info,
            name: format!("Guest {place}"),
            state: "not watching".to_owned(),
            since: "never let in".to_owned(),
            until: "until 22:20".to_owned(),
        });
        lines.push(GuestLine::Note {
            text: format!("{place} wrong codes"),
        });
    }
    lines.push(GuestLine::Text {
        text: "Then press x.".to_owned(),
    });
    for (width, height) in SIZES {
        let text = screen_text(&drawn(
            screen(lines.clone(), &[], None),
            width,
            height,
            TRUECOLOR,
        )?);
        for wanted in [
            "Too many windows",
            "▶ Guest 11",
            "11 wrong codes",
            "Then press x.",
        ] {
            assert!(text.contains(wanted), "{width} lacks `{wanted}`:\n{text}");
        }
    }
    Ok(())
}

#[test]
fn every_key_goes_to_swift_as_it_is() -> TestResult {
    let mut session = drawn(screen(Vec::new(), &["esc"], None), 80, 24, TRUECOLOR)?;
    for (code, wanted) in [
        (KeyCode::Char('q'), u32::from('q')),
        (KeyCode::Char('c'), u32::from('c')),
        (KeyCode::Char('é'), u32::from('é')),
        (KeyCode::Char(' '), u32::from(' ')),
        (KeyCode::Up, KEY_UP),
        (KeyCode::BackTab, KEY_UP),
        (KeyCode::Down, KEY_DOWN),
        (KeyCode::Tab, KEY_DOWN),
        (KeyCode::Enter, KEY_ENTER),
        (KeyCode::Esc, KEY_ESC),
        (KeyCode::Backspace, KEY_BACKSPACE),
    ] {
        let action = session.handle_key(press(code))?;
        assert_eq!(action, Action::Key(wanted), "{code:?}");
        assert_eq!((action.kind(), action.index()), (13, wanted));
    }
    assert_eq!(session.handle_key(press(KeyCode::Left))?, Action::None);
    let quit = KeyEvent::new(KeyCode::Char('c'), KeyModifiers::CONTROL);
    assert_eq!(session.handle_key(quit)?, Action::Quit);
    Ok(())
}

#[test]
fn q_leaves_and_c_copies_only_where_they_are_offered() -> TestResult {
    let mut list = drawn(screen(Vec::new(), &["q"], None), 80, 24, TRUECOLOR)?;
    assert_eq!(list.handle_key(key('q'))?, Action::Quit);
    assert_eq!(list.copy_text(CopyTarget::Link), None);
    let mut link = drawn(screen(Vec::new(), &["c"], Some(LINK)), 80, 24, TRUECOLOR)?;
    let action = link.handle_key(key('c'))?;
    assert_eq!(action, Action::Copy(CopyTarget::Link));
    assert_eq!(action.index(), 2);
    assert_eq!(link.copy_text(CopyTarget::Link), Some(LINK));
    assert_eq!(link.handle_key(key('q'))?, Action::Key(u32::from('q')));
    Ok(())
}

#[test]
fn a_window_too_small_to_read_acts_on_nothing() -> TestResult {
    let mut session = drawn(screen(Vec::new(), &["x"], Some(LINK)), 40, 10, TRUECOLOR)?;
    for code in [KeyCode::Char('x'), KeyCode::Char('c'), KeyCode::Enter] {
        assert_eq!(session.handle_key(press(code))?, Action::None);
    }
    assert_eq!(session.handle_key(key('q'))?, Action::Quit);
    Ok(())
}

#[test]
fn the_panel_opens_the_guests_and_says_who_watches() -> TestResult {
    let mut state = samples::sample(Screen::Panel, NOW);
    if let Some(panel) = state.panel.as_mut() {
        panel.guests = Some(Row {
            status: Status::Ok,
            detail: "Robin is watching".to_owned(),
            note: None,
        });
    }
    let mut session = drawn(state, 80, 24, TRUECOLOR)?;
    let text = screen_text(&session);
    assert!(text.contains("Guests        ● Robin is watching"), "{text}");
    assert!(text.contains("g guests"), "{text}");
    assert_eq!(session.handle_key(key('g'))?, Action::Key(u32::from('g')));
    Ok(())
}

#[test]
fn a_line_of_an_unknown_shape_is_refused() {
    for lines in [
        r#"{"kind": "blank"}"#,
        r#"{"kind": "text", "text": "x"}"#,
        r#"{"kind": "field", "label": "Who", "value": "Leo"}"#,
    ] {
        let json =
            format!(r#"{{"screen": "guests", "guests": {{"lines": [{lines}], "keys": []}}}}"#);
        assert!(State::from_json(&json).is_ok(), "{json}");
    }
    for lines in [
        r#"{"kind": "text", "text": "x", "colour": "red"}"#,
        r#"{"kind": "text"}"#,
        r#"{"kind": "banner", "text": "x"}"#,
    ] {
        let json =
            format!(r#"{{"screen": "guests", "guests": {{"lines": [{lines}], "keys": []}}}}"#);
        assert!(State::from_json(&json).is_err(), "{json}");
    }
}
