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
// ABOUTME: Key tests: the map_key table of every screen, and the stable kind and index codes of actions.
// ABOUTME: Consent keys are checked hardest: only `y` says yes, and Enter never does.

use mirroir_relay_tui::keys::{Action, CopyTarget, Intent, map_key};
use mirroir_relay_tui::state::Screen;
use ratatui::crossterm::event::{KeyCode, KeyEvent, KeyEventKind, KeyModifiers};

use crate::common::{key, press};

fn table(screen: Screen, rows: &[(KeyEvent, Intent)]) {
    for (event, intent) in rows {
        assert_eq!(map_key(*event, screen), *intent, "{screen:?} {event:?}");
    }
}

const CTRL_C: KeyEvent = KeyEvent::new(KeyCode::Char('c'), KeyModifiers::CONTROL);

#[test]
fn checks_keys() {
    table(
        Screen::Checks,
        &[
            (key('r'), Intent::Recheck),
            (key('o'), Intent::OpenFix),
            (press(KeyCode::Up), Intent::Up),
            (key('j'), Intent::Down),
            (press(KeyCode::Esc), Intent::Quit),
            (key('q'), Intent::Quit),
            (CTRL_C, Intent::Quit),
            (press(KeyCode::Enter), Intent::Nothing),
            (key('y'), Intent::Nothing),
        ],
    );
}

#[test]
fn start_keys_match_the_checks_it_shows() {
    table(
        Screen::Start,
        &[
            (key('r'), Intent::Recheck),
            (key('o'), Intent::OpenFix),
            (key('x'), Intent::Nothing),
            (press(KeyCode::Esc), Intent::Quit),
        ],
    );
}

#[test]
fn pair_keys() {
    table(
        Screen::Pair,
        &[
            (press(KeyCode::Enter), Intent::OpenPairPage),
            (key('c'), Intent::Copy(CopyTarget::Code)),
            (CTRL_C, Intent::Quit),
            (press(KeyCode::Esc), Intent::Quit),
            (key('y'), Intent::Nothing),
        ],
    );
}

#[test]
fn confirm_keys_only_y_says_yes() {
    table(
        Screen::Confirm,
        &[
            (key('y'), Intent::ConfirmYes),
            (key('Y'), Intent::Nothing),
            (key('n'), Intent::ConfirmNo),
            (press(KeyCode::Enter), Intent::ConfirmNo),
            (press(KeyCode::Esc), Intent::ConfirmNo),
            (key('q'), Intent::ConfirmNo),
            (CTRL_C, Intent::Quit),
            (key('a'), Intent::Nothing),
            (press(KeyCode::Char(' ')), Intent::Nothing),
        ],
    );
}

#[test]
fn terms_keys() {
    table(
        Screen::Terms,
        &[
            (key('a'), Intent::AcceptTerms),
            (key('t'), Intent::OpenTerms),
            (press(KeyCode::Enter), Intent::Nothing),
            (key('y'), Intent::Nothing),
            (press(KeyCode::Esc), Intent::Quit),
        ],
    );
}

#[test]
fn connect_keys() {
    table(
        Screen::Connect,
        &[
            (key('c'), Intent::Copy(CopyTarget::McpUrl)),
            (key('x'), Intent::Nothing),
            (key('q'), Intent::Quit),
        ],
    );
}

#[test]
fn panel_keys_have_no_listen_key() {
    table(
        Screen::Panel,
        &[
            (key('x'), Intent::Refuse),
            (key('d'), Intent::Remove),
            (press(KeyCode::Enter), Intent::Details),
            (key('c'), Intent::Copy(CopyTarget::McpUrl)),
            (press(KeyCode::Down), Intent::Down),
            (key('k'), Intent::Up),
            (key('l'), Intent::Nothing),
            (key('y'), Intent::Nothing),
            (key('q'), Intent::Quit),
            (CTRL_C, Intent::Quit),
        ],
    );
}

#[test]
fn releases_and_repeats_mean_nothing() {
    for kind in [KeyEventKind::Release, KeyEventKind::Repeat] {
        let mut event = key('y');
        event.kind = kind;
        assert_eq!(map_key(event, Screen::Confirm), Intent::Nothing);
    }
}

#[test]
fn other_control_keys_mean_nothing() {
    let event = KeyEvent::new(KeyCode::Char('x'), KeyModifiers::CONTROL);
    assert_eq!(map_key(event, Screen::Panel), Intent::Nothing);
}

#[test]
fn action_codes_are_stable() {
    let cases = [
        (Action::None, 0, 0),
        (Action::Quit, 1, 0),
        (Action::Recheck, 2, 0),
        (Action::OpenFix(3), 3, 3),
        (Action::OpenPairPage, 4, 0),
        (Action::ConfirmYes, 5, 0),
        (Action::ConfirmNo, 6, 0),
        (Action::AcceptTerms, 7, 0),
        (Action::OpenTerms, 8, 0),
        (Action::Refuse(1), 9, 1),
        (Action::Remove(2), 10, 2),
        (Action::Copy(CopyTarget::Code), 11, 0),
        (Action::Copy(CopyTarget::McpUrl), 11, 1),
        (Action::Failed(6), 12, 6),
    ];
    for (action, kind, index) in cases {
        assert_eq!((action.kind(), action.index()), (kind, index), "{action:?}");
    }
}
