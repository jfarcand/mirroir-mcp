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
// ABOUTME: Pure key mapping: a key press on a screen becomes an Intent, and an Intent an Action for Swift.
// ABOUTME: Action kinds are the stable u32 codes of the C ABI; selection moves stay inside Rust.

//! Key presses to intents, intents to actions.

use ratatui::crossterm::event::{KeyCode, KeyEvent, KeyEventKind, KeyModifiers};

use crate::state::Screen;

/// Action kind: nothing happened before the timeout (Swift's polling tick).
pub const KIND_NONE: u32 = 0;
/// Action kind: Esc, q or Ctrl-C.
pub const KIND_QUIT: u32 = 1;
/// Action kind: `r`, run the checks again (This Mac and Start).
pub const KIND_RECHECK: u32 = 2;
/// Action kind: `o`, open the selected check's `fix_url` (index = row in `checks`).
pub const KIND_OPEN_FIX: u32 = 3;
/// Action kind: Enter on Pair, open the pairing page.
pub const KIND_OPEN_PAIR_PAGE: u32 = 4;
/// Action kind: `y` on Confirm.
pub const KIND_CONFIRM_YES: u32 = 5;
/// Action kind: `n`, Enter, Esc or q on Confirm.
pub const KIND_CONFIRM_NO: u32 = 6;
/// Action kind: `a` on Terms.
pub const KIND_ACCEPT_TERMS: u32 = 7;
/// Action kind: `t` on Terms.
pub const KIND_OPEN_TERMS: u32 = 8;
/// Action kind: `x` on the panel, refuse the selected request (index = pending row).
pub const KIND_REFUSE: u32 = 9;
/// Action kind: `d` on a client's details, remove the selected client's access (index = allowed row).
pub const KIND_REMOVE: u32 = 10;
/// Action kind: `c`, copy a value on this Mac (index = [`CopyTarget`]).
pub const KIND_COPY: u32 = 11;
/// Action kind: the terminal failed while waiting for a key (index = the error code); it is restored.
pub const KIND_FAILED: u32 = 12;

/// Action kind: a key of the guests screens, or `g` on the panel (index = the key: its Unicode
/// scalar value, or one of the `KEY_*` codes past the last of them).
pub const KIND_KEY: u32 = 13;

/// Key code: Up or Shift-Tab.
pub const KEY_UP: u32 = 0x0011_0000;
/// Key code: Down or Tab.
pub const KEY_DOWN: u32 = 0x0011_0001;
/// Key code: Enter.
pub const KEY_ENTER: u32 = 0x0011_0002;
/// Key code: Esc.
pub const KEY_ESC: u32 = 0x0011_0003;
/// Key code: Backspace.
pub const KEY_BACKSPACE: u32 = 0x0011_0004;

/// Which value `c` copies.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CopyTarget {
    /// The pairing code.
    Code,
    /// The connector address (`mcp_url`).
    McpUrl,
    /// The private link on a guests screen.
    Link,
}

impl CopyTarget {
    /// The `index` of a copy action.
    #[must_use]
    pub const fn index(self) -> u32 {
        match self {
            Self::Code => 0,
            Self::McpUrl => 1,
            Self::Link => 2,
        }
    }
}

/// What a key means on a screen, before the selection is applied.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Intent {
    /// The key means nothing here.
    Nothing,
    /// Leave the app.
    Quit,
    /// Run the checks again.
    Recheck,
    /// Open the selected check's fix.
    OpenFix,
    /// Open the pairing page.
    OpenPairPage,
    /// Yes, pair this Mac.
    ConfirmYes,
    /// No, cancel the pairing.
    ConfirmNo,
    /// Accept the certificate terms.
    AcceptTerms,
    /// Open the certificate terms.
    OpenTerms,
    /// Refuse the selected request.
    Refuse,
    /// Remove the selected client's access.
    Remove,
    /// Show the selected row's details.
    Details,
    /// Leave the details for the panel.
    Back,
    /// Copy a value.
    Copy(CopyTarget),
    /// A key whose meaning is Swift's.
    Key(u32),
    /// Move the selection up.
    Up,
    /// Move the selection down.
    Down,
}

/// What the app returns to Swift.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Action {
    /// Nothing happened (timeout, resize, a key with no meaning).
    None,
    /// Leave the app.
    Quit,
    /// Run the checks again.
    Recheck,
    /// Open the fix of the check at this row.
    OpenFix(u32),
    /// Open the pairing page.
    OpenPairPage,
    /// Yes, pair this Mac.
    ConfirmYes,
    /// No, cancel the pairing.
    ConfirmNo,
    /// Accept the certificate terms.
    AcceptTerms,
    /// Open the certificate terms.
    OpenTerms,
    /// Refuse the request at this pending row.
    Refuse(u32),
    /// Remove the access of the client at this allowed row.
    Remove(u32),
    /// Copy this value on this Mac.
    Copy(CopyTarget),
    /// A key whose meaning is Swift's.
    Key(u32),
    /// The terminal failed with this error code.
    Failed(i32),
}

impl Action {
    /// The stable `kind` code of the C ABI.
    #[must_use]
    pub const fn kind(self) -> u32 {
        match self {
            Self::None => KIND_NONE,
            Self::Quit => KIND_QUIT,
            Self::Recheck => KIND_RECHECK,
            Self::OpenFix(_) => KIND_OPEN_FIX,
            Self::OpenPairPage => KIND_OPEN_PAIR_PAGE,
            Self::ConfirmYes => KIND_CONFIRM_YES,
            Self::ConfirmNo => KIND_CONFIRM_NO,
            Self::AcceptTerms => KIND_ACCEPT_TERMS,
            Self::OpenTerms => KIND_OPEN_TERMS,
            Self::Refuse(_) => KIND_REFUSE,
            Self::Remove(_) => KIND_REMOVE,
            Self::Copy(_) => KIND_COPY,
            Self::Key(_) => KIND_KEY,
            Self::Failed(_) => KIND_FAILED,
        }
    }

    /// The `index` of the C ABI: a row, a key, a copy target or an error code; 0 when unused.
    #[must_use]
    pub const fn index(self) -> u32 {
        match self {
            Self::OpenFix(row) | Self::Refuse(row) | Self::Remove(row) | Self::Key(row) => row,
            Self::Copy(target) => target.index(),
            Self::Failed(code) => code.unsigned_abs(),
            _ => 0,
        }
    }

    /// The action's name, as the preview's status line shows it.
    #[must_use]
    pub const fn name(self) -> &'static str {
        match self {
            Self::None => "none",
            Self::Quit => "quit",
            Self::Recheck => "recheck",
            Self::OpenFix(_) => "open_fix",
            Self::OpenPairPage => "open_pair_page",
            Self::ConfirmYes => "confirm_yes",
            Self::ConfirmNo => "confirm_no",
            Self::AcceptTerms => "accept_terms",
            Self::OpenTerms => "open_terms",
            Self::Refuse(_) => "refuse",
            Self::Remove(_) => "remove",
            Self::Copy(_) => "copy",
            Self::Key(_) => "key",
            Self::Failed(_) => "failed",
        }
    }
}

/// Maps a key event on a screen to what it means there.
///
/// Only presses count (a release or repeat means nothing). Ctrl-C quits everywhere. On the
/// confirm screen only `y` says yes; Enter, Esc, `n` and `q` all say no.
#[must_use]
pub fn map_key(key: KeyEvent, screen: Screen) -> Intent {
    if key.kind != KeyEventKind::Press {
        return Intent::Nothing;
    }
    if key.modifiers.contains(KeyModifiers::CONTROL) {
        return if key.code == KeyCode::Char('c') {
            Intent::Quit
        } else {
            Intent::Nothing
        };
    }
    if screen == Screen::Confirm {
        return match key.code {
            KeyCode::Char('y') => Intent::ConfirmYes,
            KeyCode::Char('n' | 'q') | KeyCode::Enter | KeyCode::Esc => Intent::ConfirmNo,
            _ => Intent::Nothing,
        };
    }
    if screen == Screen::Guests {
        return key_code(key.code).map_or(Intent::Nothing, Intent::Key);
    }
    if matches!(key.code, KeyCode::Esc | KeyCode::Char('q')) {
        return Intent::Quit;
    }
    match screen {
        Screen::Checks | Screen::Start => map_checks(key.code),
        Screen::Pair => match key.code {
            KeyCode::Enter => Intent::OpenPairPage,
            KeyCode::Char('c') => Intent::Copy(CopyTarget::Code),
            _ => Intent::Nothing,
        },
        Screen::Terms => match key.code {
            KeyCode::Char('a') => Intent::AcceptTerms,
            KeyCode::Char('t') => Intent::OpenTerms,
            _ => Intent::Nothing,
        },
        Screen::Connect => match key.code {
            KeyCode::Char('c') => Intent::Copy(CopyTarget::McpUrl),
            _ => Intent::Nothing,
        },
        Screen::Panel => map_panel(key.code),
        Screen::Confirm | Screen::Guests => Intent::Nothing,
    }
}

/// The code of a key the guests screens use; `None` for any other.
fn key_code(code: KeyCode) -> Option<u32> {
    match code {
        KeyCode::Char(character) => Some(u32::from(character)),
        KeyCode::Up | KeyCode::BackTab => Some(KEY_UP),
        KeyCode::Down | KeyCode::Tab => Some(KEY_DOWN),
        KeyCode::Enter => Some(KEY_ENTER),
        KeyCode::Esc => Some(KEY_ESC),
        KeyCode::Backspace => Some(KEY_BACKSPACE),
        _ => None,
    }
}

/// Maps a key event on a panel row's details: Esc goes back to the panel, and no key moves the
/// selection under them. The other keys mean what they mean on the panel.
#[must_use]
pub fn map_details_key(key: KeyEvent) -> Intent {
    match map_key(key, Screen::Panel) {
        Intent::Quit if key.code == KeyCode::Esc => Intent::Back,
        Intent::Up | Intent::Down | Intent::Details => Intent::Nothing,
        other => other,
    }
}

fn map_checks(code: KeyCode) -> Intent {
    match code {
        KeyCode::Char('r') => Intent::Recheck,
        KeyCode::Char('o') => Intent::OpenFix,
        other => map_move(other),
    }
}

fn map_panel(code: KeyCode) -> Intent {
    match code {
        KeyCode::Char('x') => Intent::Refuse,
        KeyCode::Char('d') => Intent::Remove,
        KeyCode::Enter => Intent::Details,
        KeyCode::Char('c') => Intent::Copy(CopyTarget::McpUrl),
        KeyCode::Char('g') => Intent::Key(u32::from('g')),
        other => map_move(other),
    }
}

const fn map_move(code: KeyCode) -> Intent {
    match code {
        KeyCode::Up | KeyCode::Char('k') => Intent::Up,
        KeyCode::Down | KeyCode::Char('j') => Intent::Down,
        _ => Intent::Nothing,
    }
}
