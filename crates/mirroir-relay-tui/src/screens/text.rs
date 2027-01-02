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
// ABOUTME: Text helpers the screens share: hosts, countdowns, ages, padding, cutting and status marks.
// ABOUTME: Pure functions over strings and numbers; widths count terminal columns, not bytes.

//! Text helpers the screens share.

use std::mem;

use ratatui::text::{Line, Span};

use crate::state::{Row, Status};
use crate::theme::{Glyph, Role, Theme};

/// Seconds in a minute.
const MINUTE: u64 = 60;
/// Seconds in an hour.
const HOUR: u64 = 3600;
/// Seconds in a day.
const DAY: u64 = 86_400;

/// Columns of a field's label.
const FIELD_LABEL_WIDTH: usize = 14;

/// The host of a URL: what sits between `://` and the next `/`, or the text itself.
#[must_use]
pub fn host_of(url: &str) -> &str {
    let rest = url.split_once("://").map_or(url, |(_, rest)| rest);
    rest.split('/').next().unwrap_or(rest)
}

/// The width of a text in terminal columns.
#[must_use]
pub fn width(text: &str) -> usize {
    Span::raw(text).width()
}

/// Cuts a text to `room` columns, ending it with the theme's ellipsis when cut.
#[must_use]
pub fn truncate(text: &str, room: usize, theme: Theme) -> String {
    if width(text) <= room {
        return text.to_owned();
    }
    let ellipsis = theme.glyph(Glyph::Ellipsis);
    let keep = room.saturating_sub(width(ellipsis));
    let mut out = String::new();
    for character in text.chars() {
        let mut next = out.clone();
        next.push(character);
        if width(&next) > keep {
            break;
        }
        out = next;
    }
    out.push_str(ellipsis);
    out
}

/// Splits a text into pieces of at most `room` columns (at least one column), cutting between
/// characters; an empty text gives one empty piece.
#[must_use]
pub fn chunks(text: &str, room: usize) -> Vec<String> {
    let room = room.max(1);
    let mut pieces = Vec::new();
    let mut current = String::new();
    for character in text.chars() {
        let mut next = current.clone();
        next.push(character);
        if width(&next) > room && !current.is_empty() {
            pieces.push(mem::take(&mut current));
            current.push(character);
        } else {
            current = next;
        }
    }
    if !current.is_empty() || pieces.is_empty() {
        pieces.push(current);
    }
    pieces
}

/// Wraps a text at spaces into lines of at most `room` columns (at least one column); a word
/// wider than `room` is split by [`chunks`]. Always gives at least one line.
#[must_use]
pub fn wrap_words(text: &str, room: usize) -> Vec<String> {
    let room = room.max(1);
    let mut lines = Vec::new();
    let mut current = String::new();
    for word in text.split(' ') {
        let candidate = if current.is_empty() {
            word.to_owned()
        } else {
            format!("{current} {word}")
        };
        if width(&candidate) <= room {
            current = candidate;
            continue;
        }
        if !current.is_empty() {
            lines.push(mem::take(&mut current));
        }
        let mut pieces = chunks(word, room);
        current = pieces.pop().unwrap_or_default();
        lines.extend(pieces);
    }
    lines.push(current);
    lines
}

/// A value under a label that never cuts it: each piece of `text`, at most `room` columns
/// after the indent, on its own line, indented and styled as code.
#[must_use]
pub fn value_lines(text: &str, indent: usize, room: usize, theme: Theme) -> Vec<Line<'static>> {
    chunks(text, room.saturating_sub(indent))
        .iter()
        .map(|piece| value(piece, indent, theme))
        .collect()
}

/// Pads a text with spaces to `room` columns, cutting it first when it is wider.
#[must_use]
pub fn pad(text: &str, room: usize, theme: Theme) -> String {
    let mut out = truncate(text, room, theme);
    let missing = room.saturating_sub(width(&out));
    out.push_str(&" ".repeat(missing));
    out
}

/// The time left until `deadline`, as `m:ss` (or `h:mm:ss`), `0:00` once it has passed.
#[must_use]
pub fn countdown(deadline: u64, now: u64) -> String {
    let left = deadline.saturating_sub(now);
    let (hours, minutes, seconds) = (left / HOUR, (left % HOUR) / MINUTE, left % MINUTE);
    if hours > 0 {
        format!("{hours}:{minutes:02}:{seconds:02}")
    } else {
        format!("{minutes}:{seconds:02}")
    }
}

/// How long ago something happened: `2 s ago`, `5 min ago`, `3 h ago`, `2 d ago`.
#[must_use]
pub fn age(seconds: u64) -> String {
    if seconds < MINUTE {
        format!("{seconds} s ago")
    } else if seconds < HOUR {
        format!("{} min ago", seconds / MINUTE)
    } else if seconds < DAY {
        format!("{} h ago", seconds / HOUR)
    } else {
        format!("{} d ago", seconds / DAY)
    }
}

/// The glyph and role of a status.
#[must_use]
pub const fn mark(status: Status) -> (Glyph, Role) {
    match status {
        Status::Ok => (Glyph::Ok, Role::Ok),
        Status::Fail => (Glyph::Fail, Role::Fail),
        Status::Wait => (Glyph::Wait, Role::Wait),
        Status::Info => (Glyph::Info, Role::Muted),
    }
}

/// A status line: the status glyph, then the text.
#[must_use]
pub fn status_line(status: Status, text: &str, theme: Theme) -> Line<'static> {
    let (glyph, role) = mark(status);
    Line::from(vec![
        Span::styled(format!("{} ", theme.glyph(glyph)), theme.style(role)),
        Span::styled(text.to_owned(), theme.style(Role::Text)),
    ])
}

/// A row's line: its status glyph, its detail, and its note in a muted column.
#[must_use]
pub fn row_line(row: &Row, detail_width: usize, theme: Theme) -> Line<'static> {
    let mut line = status_line(row.status, &pad(&row.detail, detail_width, theme), theme);
    if let Some(note) = &row.note {
        line.push_span(Span::styled(format!("  {note}"), theme.style(Role::Muted)));
    }
    line
}

/// A plain line of body text.
#[must_use]
pub fn plain(text: &str, theme: Theme) -> Line<'static> {
    Line::from(Span::styled(text.to_owned(), theme.style(Role::Text)))
}

/// A muted line.
#[must_use]
pub fn muted(text: &str, theme: Theme) -> Line<'static> {
    Line::from(Span::styled(text.to_owned(), theme.style(Role::Muted)))
}

/// A value to read or copy, indented, styled as code.
#[must_use]
pub fn value(text: &str, indent: usize, theme: Theme) -> Line<'static> {
    Line::from(vec![
        Span::raw(" ".repeat(indent)),
        Span::styled(text.to_owned(), theme.style(Role::Code)),
    ])
}

/// A section's title, and a rule to the end of the line.
#[must_use]
pub fn heading(title: &str, room: usize, theme: Theme) -> Line<'static> {
    let rule = theme.rule().repeat(room.saturating_sub(width(title) + 1));
    Line::from(vec![
        Span::styled(format!("{title} "), theme.style(Role::Text)),
        Span::styled(rule, theme.style(Role::Border)),
    ])
}

/// A row of a list: behind the pointer when it is the chosen one.
#[must_use]
pub fn chosen_line(columns: String, chosen: bool, theme: Theme) -> Line<'static> {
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

/// A label and its value; a value too wide for the line goes on below itself.
#[must_use]
pub fn field_lines(
    label: &str,
    value: &str,
    role: Role,
    width: usize,
    theme: Theme,
) -> Vec<Line<'static>> {
    chunks(value, width.saturating_sub(FIELD_LABEL_WIDTH))
        .into_iter()
        .enumerate()
        .map(|(position, piece)| {
            let label = if position == 0 { label } else { "" };
            Line::from(vec![
                Span::styled(
                    pad(label, FIELD_LABEL_WIDTH, theme),
                    theme.style(Role::Muted),
                ),
                Span::styled(piece, theme.style(role)),
            ])
        })
        .collect()
}
