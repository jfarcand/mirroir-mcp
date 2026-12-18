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
// ABOUTME: One panel row in full: who asks or has access, from where and until when.
// ABOUTME: The only place that removes access, so a single key on the panel never does.

//! The details of a panel row.

use ratatui::text::{Line, Span};

use crate::screens::panel::{Selected, selected};
use crate::screens::text::{age, chunks, muted, pad};
use crate::screens::{Body, KeyHint, View};
use crate::theme::{Role, Theme};

/// Columns of the labels.
const LABEL_WIDTH: usize = 14;

/// The row the details show: the selected one.
fn shown(view: &View) -> Option<Selected> {
    view.selection
        .and_then(|selection| selected(view.state, selection))
}

/// The body: one value per label, none of them cut, then what the keys do.
#[must_use]
pub fn body(view: &View, width: u16) -> Body {
    let (state, theme) = (view.state, view.theme);
    let width = usize::from(width);
    let field =
        |label: &str, value: &str, role: Role| field_lines(label, value, role, width, theme);
    let mut lines = Vec::new();
    match shown(view) {
        Some(Selected::Pending(row)) => {
            if let Some(request) = state.pending.get(row) {
                lines.extend(field("Client", &request.client, Role::Text));
                lines.extend(field("Goes back to", &request.host, Role::Text));
                lines.extend(field("Asked from", &request.address, Role::Text));
                lines.extend(field("Asked", &age(request.age_s), Role::Text));
                lines.extend(field("Code", &request.code, Role::Code));
                lines.push(Line::default());
                lines.push(muted("To allow it, type this code on its page.", theme));
            }
        }
        Some(Selected::Allowed(row)) => {
            if let Some(client) = state.allowed.get(row) {
                lines.extend(field("Client", &client.client, Role::Text));
                lines.extend(field("Goes back to", &client.host, Role::Text));
                lines.extend(field("Allowed", &client.created, Role::Text));
                lines.extend(field("Renewed", &client.renewed, Role::Text));
                lines.extend(field("Access ends", &client.ends, Role::Text));
                lines.push(Line::default());
                lines.push(muted(
                    "Once removed, it has to ask for access again.",
                    theme,
                ));
            }
        }
        None => {}
    }
    Body {
        lines,
        wrap: false,
        focus: None,
    }
}

/// A label and its value; a value too wide for the line goes on below itself.
fn field_lines(
    label: &str,
    value: &str,
    role: Role,
    width: usize,
    theme: Theme,
) -> Vec<Line<'static>> {
    chunks(value, width.saturating_sub(LABEL_WIDTH))
        .into_iter()
        .enumerate()
        .map(|(position, piece)| {
            let label = if position == 0 { label } else { "" };
            Line::from(vec![
                Span::styled(pad(label, LABEL_WIDTH, theme), theme.style(Role::Muted)),
                Span::styled(piece, theme.style(role)),
            ])
        })
        .collect()
}

/// The keys: refuse a request or remove a client, then back.
#[must_use]
pub fn keys(view: &View) -> Vec<KeyHint> {
    let act = match shown(view) {
        Some(Selected::Pending(_)) => Some(KeyHint::new("x", "refuse", "refuse")),
        Some(Selected::Allowed(_)) => Some(KeyHint::new("d", "remove access", "remove")),
        None => None,
    };
    act.into_iter()
        .chain([KeyHint::new("esc", "back", "back")])
        .collect()
}
