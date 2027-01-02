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
// ABOUTME: Setup step 2, "Pair": the page to open, the code to enter in a box, its countdown, the key fingerprint.
// ABOUTME: Enter opens the page; `c` copies the code; the body waits for the relay to approve.

//! Setup step 2: the pairing code.

use ratatui::text::{Line, Span};

use crate::screens::text::{countdown, muted, plain};
use crate::screens::{Body, KeyHint, View};
use crate::state::{Pair, State};
use crate::theme::{Glyph, Role, Theme};

/// Columns of space each side of the code inside its box.
const CODE_PADDING: usize = 2;
/// Columns before the box.
const BOX_INDENT: usize = 4;

/// The body: the two steps, the boxed code with its countdown, the progress note and the fingerprint.
#[must_use]
pub fn body(view: &View) -> Body {
    let theme = view.theme;
    let mut lines = vec![
        plain("Pair this Mac with your relay account.", theme),
        Line::default(),
    ];
    if let Some(account) = approved_by(view.state) {
        let ellipsis = theme.glyph(Glyph::Ellipsis);
        lines.push(plain(&format!("Approved by {account}."), theme));
        lines.push(Line::styled(
            format!("Registering this Mac with the relay{ellipsis}"),
            theme.style(Role::Wait),
        ));
    } else if let Some(pair) = &view.state.pair {
        lines.push(Line::from(vec![
            Span::styled("1. Open  ", theme.style(Role::Text)),
            Span::styled(pair.uri.clone(), theme.style(Role::Code)),
        ]));
        lines.push(plain("2. Sign in, and enter this code:", theme));
        lines.push(Line::default());
        lines.extend(code_box(pair, view.now, theme));
        lines.push(Line::default());
        let ellipsis = theme.glyph(Glyph::Ellipsis);
        let note = pair
            .notice
            .clone()
            .unwrap_or_else(|| format!("Waiting for you to approve it there{ellipsis}"));
        lines.push(Line::styled(note, theme.style(Role::Wait)));
        lines.push(Line::from(vec![
            Span::styled("Key fingerprint  ", theme.style(Role::Muted)),
            Span::styled(pair.fingerprint.clone(), theme.style(Role::Text)),
        ]));
    } else {
        lines.push(muted("Asking the relay for a code", theme));
    }
    Body {
        lines,
        wrap: true,
        focus: None,
        fixed: 0,
    }
}

/// The account whose pairing was confirmed, once the code has done its work.
#[must_use]
pub fn approved_by(state: &State) -> Option<&str> {
    state.pair.as_ref()?.approved_by.as_deref()
}

/// The keys: the page and the code only while the code is wanted.
#[must_use]
pub fn keys(state: &State) -> Vec<KeyHint<'static>> {
    let mut keys = Vec::new();
    if approved_by(state).is_none() {
        keys.push(KeyHint::new("enter", "open the page", "open"));
        keys.push(KeyHint::new("c", "copy the code", "copy"));
    }
    keys.push(KeyHint::new("esc", "quit", "quit"));
    keys
}

/// The code in a box, its countdown beside it.
fn code_box(pair: &Pair, now: u64, theme: Theme) -> Vec<Line<'static>> {
    let border = theme.border();
    let inner = Span::raw(pair.code.as_str()).width() + CODE_PADDING * 2;
    let indent = " ".repeat(BOX_INDENT);
    let horizontal_top = border.horizontal_top.repeat(inner);
    let horizontal_bottom = border.horizontal_bottom.repeat(inner);
    let frame = theme.style(Role::Border);
    let padding = " ".repeat(CODE_PADDING);
    vec![
        Line::from(vec![
            Span::raw(indent.clone()),
            Span::styled(
                format!("{}{horizontal_top}{}", border.top_left, border.top_right),
                frame,
            ),
        ]),
        Line::from(vec![
            Span::raw(indent.clone()),
            Span::styled(border.vertical_left, frame),
            Span::styled(
                format!("{padding}{}{padding}", pair.code),
                theme.style(Role::Code),
            ),
            Span::styled(border.vertical_right, frame),
            Span::styled(
                format!("   good for {}", countdown(pair.expires_at, now)),
                theme.style(Role::Muted),
            ),
        ]),
        Line::from(vec![
            Span::raw(indent),
            Span::styled(
                format!(
                    "{}{horizontal_bottom}{}",
                    border.bottom_left, border.bottom_right
                ),
                frame,
            ),
        ]),
    ]
}
