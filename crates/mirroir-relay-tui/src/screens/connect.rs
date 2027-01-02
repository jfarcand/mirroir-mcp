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
// ABOUTME: Setup step 5, "Connect": the /mcp address in full, where to add it, and the first requests.
// ABOUTME: `c` copies the address; a request shows here with the code to type on the client's page.

//! Setup step 5: the connector address.

use ratatui::text::{Line, Span};

use crate::screens::panel::pending_lines;
use crate::screens::text::{muted, plain, value};
use crate::screens::{Body, View};
use crate::theme::{Glyph, Role};

/// Columns before the address.
const URL_INDENT: usize = 3;
/// Columns of the client names in the "where to add it" lines.
const CLIENT_WIDTH: usize = 9;

/// The body: the address, the two places to add it, and any request, in `width` columns.
#[must_use]
pub fn body(view: &View, width: u16) -> Body {
    let theme = view.theme;
    let state = view.state;
    let mut lines = vec![
        plain("Add this address as a connector:", theme),
        Line::default(),
    ];
    if let Some(url) = &state.mcp_url {
        lines.push(value(url, URL_INDENT, theme));
        lines.push(Line::default());
    }
    let chevron = theme.glyph(Glyph::Chevron);
    for (client, path) in [
        (
            "Claude",
            format!("Settings {chevron} Connectors {chevron} Add custom connector"),
        ),
        (
            "ChatGPT",
            format!("Settings {chevron} Connectors {chevron} Create"),
        ),
    ] {
        lines.push(Line::from(vec![
            Span::styled(format!("{client:<CLIENT_WIDTH$}"), theme.style(Role::Text)),
            Span::styled(path, theme.style(Role::Muted)),
        ]));
    }
    lines.push(Line::default());
    if state.pending.is_empty() {
        lines.push(muted(
            "When it asks for access, its request appears here.",
            theme,
        ));
    } else {
        for request in &state.pending {
            lines.extend(pending_lines(request, false, usize::from(width), theme));
        }
    }
    Body {
        lines,
        wrap: true,
        focus: None,
        fixed: 0,
    }
}
