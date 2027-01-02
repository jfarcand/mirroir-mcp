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
// ABOUTME: Setup step 1, "This Mac": the checks with their fix hints; `o` opens the selected fix.
// ABOUTME: The selection moves among the checks that carry a fix_url, the only ones `o` can open.

//! Setup step 1: this Mac's checks.

use ratatui::text::{Line, Span};

use crate::screens::text::{self, plain};
use crate::screens::{Body, KeyHint, View};
use crate::state::{Check, State, Status};
use crate::theme::{Role, Theme};

/// Columns before every line of a fix hint, its wrapped lines included.
const HINT_INDENT: usize = 2;

/// The rows of the checks that carry a `fix_url`, in order.
#[must_use]
pub fn fixable_rows(checks: &[Check]) -> Vec<usize> {
    checks
        .iter()
        .enumerate()
        .filter(|(_, check)| check.fix_url.is_some())
        .map(|(row, _)| row)
        .collect()
}

/// The check row the selection points at, when any check has a fix.
#[must_use]
pub fn selected_row(checks: &[Check], selection: usize) -> Option<usize> {
    let rows = fixable_rows(checks);
    if rows.is_empty() {
        None
    } else {
        rows.get(selection % rows.len()).copied()
    }
}

/// The body: a line of what mirroir is, then every check, in `width` columns.
#[must_use]
pub fn body(view: &View, width: u16) -> Body {
    let theme = view.theme;
    let checks = &view.state.checks;
    let mut lines = vec![
        plain(
            "Your iPhone, driven by Claude or ChatGPT from anywhere.",
            theme,
        ),
        Line::default(),
    ];
    let marked = marked_row(view);
    let mut focus = None;
    for (row, check) in checks.iter().enumerate() {
        if marked == Some(row) {
            focus = Some(lines.len());
        }
        lines.extend(check_lines(check, marked == Some(row), width, theme));
    }
    Body {
        lines,
        wrap: true,
        focus,
        fixed: 0,
    }
}

/// The check row to mark as selected: only when several checks have a fix to choose from.
#[must_use]
pub fn marked_row(view: &View) -> Option<usize> {
    let checks = &view.state.checks;
    if fixable_rows(checks).len() > 1 {
        view.selection
            .and_then(|selection| selected_row(checks, selection))
    } else {
        None
    }
}

/// A check's lines: the mark, name and detail, then its fix hint when it did not pass, wrapped
/// to `width` columns with every line indented.
#[must_use]
pub fn check_lines(check: &Check, marked: bool, width: u16, theme: Theme) -> Vec<Line<'static>> {
    let (glyph, role) = text::mark(check.status);
    let name_role = if marked { Role::Selected } else { Role::Text };
    let mut lines = vec![Line::from(vec![
        Span::styled(format!("{} ", theme.glyph(glyph)), theme.style(role)),
        Span::styled(check.name.clone(), theme.style(name_role)),
        Span::styled(format!("  {}", check.detail), theme.style(Role::Muted)),
    ])];
    if check.status != Status::Ok
        && let Some(hint) = &check.fix_hint
    {
        let room = usize::from(width).saturating_sub(HINT_INDENT);
        for piece in text::wrap_words(hint, room) {
            lines.push(Line::from(vec![
                Span::raw(" ".repeat(HINT_INDENT)),
                Span::styled(piece, theme.style(Role::Muted)),
            ]));
        }
    }
    lines
}

/// The keys: open the fix when one exists, select among several, check again, quit.
#[must_use]
pub fn keys(state: &State) -> Vec<KeyHint<'static>> {
    let fixable = fixable_rows(&state.checks).len();
    let mut keys = Vec::new();
    if fixable > 0 {
        keys.push(KeyHint::new("o", "open the settings pane", "open"));
    }
    if fixable > 1 {
        keys.push(KeyHint::new("updown", "select", "select"));
    }
    keys.push(KeyHint::new("r", "check again", "recheck"));
    keys.push(KeyHint::new("esc", "quit", "quit"));
    keys
}
