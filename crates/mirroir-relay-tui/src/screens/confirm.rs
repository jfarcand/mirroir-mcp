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
// ABOUTME: Setup step 2, once the relay approved: names the account and asks "is that you?".
// ABOUTME: Only `y` pairs; Enter, `n`, Esc and the time limit all cancel.

//! Setup step 2: is that you?

use ratatui::text::Line;

use crate::screens::text::{countdown, muted, plain, value};
use crate::screens::{Body, View};
use crate::theme::Role;

/// Columns before the account.
const ACCOUNT_INDENT: usize = 4;

/// The body: who the relay says approved, and the question.
#[must_use]
pub fn body(view: &View) -> Body {
    let theme = view.theme;
    let mut lines = Vec::new();
    if let Some(confirm) = &view.state.confirm {
        lines.push(plain("The relay says this pairing was approved by", theme));
        lines.push(Line::default());
        lines.push(value(
            &format!("{} ({})", confirm.account, confirm.provider),
            ACCOUNT_INDENT,
            theme,
        ));
        lines.push(Line::default());
        lines.push(muted(
            "The relay supplies that name; this Mac cannot check it.",
            theme,
        ));
        lines.push(Line::styled("Is that you?", theme.style(Role::Accent)));
        lines.push(muted(
            &format!(
                "No answer in {} counts as no.",
                countdown(confirm.expires_at, view.now)
            ),
            theme,
        ));
    }
    Body {
        lines,
        wrap: true,
        focus: None,
        fixed: 0,
    }
}
