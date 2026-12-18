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
// ABOUTME: The live panel after setup: phone, relay and certificate, the requests, the allowed clients.
// ABOUTME: One selection runs down the requests then the allowed clients; `x` and `d` act on it.

//! The live panel.

use ratatui::text::{Line, Span};

use crate::screens::text::{self, age, muted, pad, value_lines};
use crate::screens::{Body, KeyHint, View};
use crate::state::{Allowed, Listening, Panel, Pending, Row, State};
use crate::theme::{Glyph, Role, Theme};

/// Columns of the row labels.
const LABEL_WIDTH: usize = 14;
/// Columns of a row's detail before its note.
const DETAIL_WIDTH: usize = 16;
/// Columns of a client's name.
const CLIENT_WIDTH: usize = 18;
/// Columns of a client's host.
const HOST_WIDTH: usize = 20;
/// Columns before the address when it takes its own line.
const URL_INDENT: usize = 2;
/// Columns before a request's code when it takes its own line.
const CODE_INDENT: usize = 4;
/// The words before a request's code, with the code on the same line.
const CODE_PROMPT: &str = "  To allow it, type this code on its page:   ";
/// The words before a request's code, with the code on the lines below.
const CODE_PROMPT_ALONE: &str = "  To allow it, type this code on its page:";

/// Which list a panel selection points into.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Selected {
    /// The request at this row of `pending`.
    Pending(usize),
    /// The client at this row of `allowed`.
    Allowed(usize),
}

/// Resolves a selection over the requests followed by the allowed clients.
#[must_use]
pub fn selected(state: &State, selection: usize) -> Option<Selected> {
    let total = state.pending.len() + state.allowed.len();
    if total == 0 {
        return None;
    }
    let position = selection % total;
    Some(if position < state.pending.len() {
        Selected::Pending(position)
    } else {
        Selected::Allowed(position - state.pending.len())
    })
}

/// What a panel row is, whatever its place: a request by its code, a client by its grant.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RowKey {
    /// The request with this code.
    Pending(String),
    /// The allowed client with this grant.
    Allowed {
        /// The grant.
        id: String,
        /// Its place among the allowed clients, for the nearest one when it is gone.
        row: usize,
    },
}

impl RowKey {
    /// Whether a snapshot still has this row, wherever it is.
    #[must_use]
    pub fn is_in(&self, state: &State) -> bool {
        match self {
            Self::Pending(code) => state.pending.iter().any(|request| &request.code == code),
            Self::Allowed { id, .. } => state.allowed.iter().any(|client| &client.id == id),
        }
    }
}

/// The key of the row a selection points at.
#[must_use]
pub fn row_key(state: &State, selection: usize) -> Option<RowKey> {
    match selected(state, selection)? {
        Selected::Pending(row) => state
            .pending
            .get(row)
            .map(|request| RowKey::Pending(request.code.clone())),
        Selected::Allowed(row) => state.allowed.get(row).map(|client| RowKey::Allowed {
            id: client.id.clone(),
            row,
        }),
    }
}

/// Where the selection goes in a new snapshot of the panel, from the row it pointed at before.
///
/// The same row wherever it moved. A row that is gone gives the nearest row of its own list, so
/// the selection never slides from the requests into the allowed clients; when no request is
/// left, nothing is selected. An allowed client that is gone with none left falls back to the
/// last row.
#[must_use]
pub fn follow(state: &State, key: &RowKey, selection: usize) -> Option<usize> {
    let pending = state.pending.len();
    match key {
        RowKey::Pending(code) => {
            let found = state
                .pending
                .iter()
                .position(|request| &request.code == code);
            found.or_else(|| pending.checked_sub(1).map(|last| selection.min(last)))
        }
        RowKey::Allowed { id, row } => {
            let found = state.allowed.iter().position(|client| &client.id == id);
            let kept = found.or_else(|| {
                state
                    .allowed
                    .len()
                    .checked_sub(1)
                    .map(|last| (*row).min(last))
            });
            kept.map(|row| row + pending).or_else(|| {
                row_count(state)
                    .checked_sub(1)
                    .map(|last| selection.min(last))
            })
        }
    }
}

/// The number of rows the selection runs over.
#[must_use]
pub fn row_count(state: &State) -> usize {
    state.pending.len() + state.allowed.len()
}

/// The body: status rows, the connector address, the requests with their codes, the allowed
/// clients.
#[must_use]
pub fn body(view: &View, width: u16) -> Body {
    let theme = view.theme;
    let state = view.state;
    let chosen = view
        .selection
        .and_then(|selection| selected(state, selection));
    let mut lines = Vec::new();
    if let Some(panel) = &state.panel {
        for (label, row) in [
            ("iPhone", &panel.phone),
            ("Relay", &panel.relay),
            ("Certificate", &panel.certificate),
        ] {
            lines.push(status_row(label, row, usize::from(width), theme));
        }
    }
    if let Some(url) = &state.mcp_url {
        lines.extend(connector_lines(url, width, theme));
    }
    if !lines.is_empty() {
        lines.push(Line::default());
    }
    let width = usize::from(width);
    lines.push(heading("Asking for access", width, theme));
    if let Some(panel) = &state.panel {
        lines.push(listening_line(panel, theme));
    }
    let mut focus = None;
    if state.pending.is_empty() {
        lines.push(muted("Nobody is asking.", theme));
    }
    for (row, request) in state.pending.iter().enumerate() {
        let is_chosen = chosen == Some(Selected::Pending(row));
        let request_lines = pending_lines(request, is_chosen, width, theme);
        if is_chosen {
            focus = Some(lines.len() + request_lines.len().saturating_sub(1));
        }
        lines.extend(request_lines);
    }
    lines.push(Line::default());
    lines.push(heading("Allowed", width, theme));
    if state.allowed.is_empty() {
        lines.push(muted("No client has access.", theme));
    }
    for (row, client) in state.allowed.iter().enumerate() {
        let is_chosen = chosen == Some(Selected::Allowed(row));
        if is_chosen {
            focus = Some(lines.len());
        }
        lines.push(allowed_line(client, is_chosen, theme));
    }
    Body {
        lines,
        wrap: false,
        focus,
    }
}

/// A request's lines: the client, then the code to type on its page. The code is never cut:
/// when it does not fit beside its prompt in `width` columns, it takes the lines below.
#[must_use]
pub fn pending_lines(
    request: &Pending,
    chosen: bool,
    width: usize,
    theme: Theme,
) -> Vec<Line<'static>> {
    let columns = format!(
        "{}{}{}",
        pad(&request.client, CLIENT_WIDTH, theme),
        pad(&request.host, HOST_WIDTH, theme),
        age(request.age_s)
    );
    let mut lines = vec![client_line(columns, chosen, theme)];
    if text::width(CODE_PROMPT) + text::width(&request.code) <= width {
        lines.push(Line::from(vec![
            Span::styled(CODE_PROMPT, theme.style(Role::Muted)),
            Span::styled(request.code.clone(), theme.style(Role::Code)),
        ]));
    } else {
        lines.push(muted(CODE_PROMPT_ALONE, theme));
        lines.extend(value_lines(&request.code, CODE_INDENT, width, theme));
    }
    lines
}

/// The connector address under its label, whole: beside the label when it fits in `width`
/// columns, otherwise on the lines below.
fn connector_lines(url: &str, width: u16, theme: Theme) -> Vec<Line<'static>> {
    let width = usize::from(width);
    let label = Span::styled(
        pad("Connector", LABEL_WIDTH, theme),
        theme.style(Role::Text),
    );
    if LABEL_WIDTH + text::width(url) <= width {
        return vec![Line::from(vec![
            label,
            Span::styled(url.to_owned(), theme.style(Role::Code)),
        ])];
    }
    let mut lines = vec![Line::from(label)];
    lines.extend(value_lines(url, URL_INDENT, width, theme));
    lines
}

fn allowed_line(client: &Allowed, chosen: bool, theme: Theme) -> Line<'static> {
    let columns = format!(
        "{}{}since {}",
        pad(&client.client, CLIENT_WIDTH, theme),
        pad(&client.host, HOST_WIDTH, theme),
        client.since
    );
    client_line(columns, chosen, theme)
}

fn client_line(columns: String, chosen: bool, theme: Theme) -> Line<'static> {
    if chosen {
        Line::from(vec![
            Span::styled(
                format!("{} ", theme.glyph(Glyph::Pointer)),
                theme.style(Role::Accent),
            ),
            Span::styled(columns, theme.style(Role::Selected)),
        ])
    } else {
        Line::from(vec![
            Span::raw("  "),
            Span::styled(columns, theme.style(Role::Text)),
        ])
    }
}

fn status_row(label: &str, row: &Row, width: usize, theme: Theme) -> Line<'static> {
    let (_, role) = text::mark(row.status);
    let mut line = Line::from(vec![
        Span::styled(pad(label, LABEL_WIDTH, theme), theme.style(Role::Text)),
        Span::styled(format!("{} ", theme.glyph(Glyph::Dot)), theme.style(role)),
        Span::styled(
            pad(&row.detail, DETAIL_WIDTH, theme),
            theme.style(Role::Text),
        ),
    ]);
    if let Some(note) = &row.note {
        let room = width.saturating_sub(line.width());
        line.push_span(Span::styled(
            text::truncate(note, room, theme),
            theme.style(Role::Muted),
        ));
    }
    line
}

fn heading(title: &str, width: usize, theme: Theme) -> Line<'static> {
    let rule = theme
        .rule()
        .repeat(width.saturating_sub(text::width(title) + 1));
    Line::from(vec![
        Span::styled(format!("{title} "), theme.style(Role::Text)),
        Span::styled(rule, theme.style(Role::Border)),
    ])
}

fn listening_line(panel: &Panel, theme: Theme) -> Line<'static> {
    let (role, words) = match panel.listening {
        Listening::On => (Role::Ok, "Listening for requests".to_owned()),
        Listening::Busy => (
            Role::Wait,
            "Busy: `auth approve` is listening in another terminal".to_owned(),
        ),
        Listening::NoServe => (
            Role::Fail,
            "Not listening: mirroir is not running, so no request can arrive".to_owned(),
        ),
    };
    Line::from(vec![
        Span::styled(format!("{} ", theme.glyph(Glyph::Dot)), theme.style(role)),
        Span::styled(words, theme.style(Role::Muted)),
    ])
}

/// The keys: select, details and refuse when there are rows for them, copy the address, quit. `d`
/// also opens a client's details, which name it.
#[must_use]
pub fn keys(view: &View) -> Vec<KeyHint> {
    let state = view.state;
    let mut keys = Vec::new();
    if row_count(state) > 1 {
        keys.push(KeyHint::new("updown", "select", "select"));
    }
    if row_count(state) > 0 {
        keys.push(KeyHint::new("enter", "details", "open"));
    }
    if !state.pending.is_empty() {
        keys.push(KeyHint::new("x", "refuse", "refuse"));
    }
    if state.mcp_url.is_some() {
        keys.push(KeyHint::new("c", "copy connector address", "copy"));
    }
    keys.push(KeyHint::new("q", "quit", "quit"));
    keys
}
