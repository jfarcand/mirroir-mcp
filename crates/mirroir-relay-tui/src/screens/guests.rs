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
// ABOUTME: The guests screens: who the iPhone is shared with, and the steps that share it.
// ABOUTME: Lays out the lines Swift words; it holds no rule, and never cuts a name, a mark, a code or a link.

//! The guests screens.

use ratatui::text::{Line, Span};

use crate::screens::text::{
    self, chosen_line, field_lines, heading, muted, pad, plain, value_lines, wrap_words,
};
use crate::screens::{Body, KeyHint, View};
use crate::state::{GuestLine, State, Status};
use crate::theme::{Glyph, Role, Theme};

/// The fewest columns of a name, with the space after it.
const NAME_MIN_WIDTH: usize = 10;
/// The space after a name.
const NAME_GAP: usize = 2;
/// Columns of what a person does now, with the space after it.
const STATE_WIDTH: usize = 17;
/// Columns of since when, with the space after it.
const SINCE_WIDTH: usize = 23;
/// Columns before a row's second line and its warnings.
const NOTE_INDENT: usize = 6;
/// Columns of the pointer and of the dot, each with its space.
const MARK_WIDTH: usize = 2;
/// The most lines of a selected person and what follows them that are kept in sight together:
/// what the smallest window leaves to the list.
const FOCUS_LINES: usize = 7;
/// The space between an instruction and its value.
const STEP_GAP: usize = 4;

/// The columns the lines of one screen share.
struct Columns {
    width: usize,
    name: usize,
    /// Whether every person fits on one line.
    one_line: bool,
    /// Where the values to read out start; `None` when they go under their instruction.
    step: Option<usize>,
}

impl Columns {
    fn of(lines: &[GuestLine], width: usize) -> Self {
        let (mut name, mut until, mut step) = (NAME_MIN_WIDTH, 0, 0);
        let mut value_width = 0;
        for line in lines {
            match line {
                GuestLine::Row {
                    name: who,
                    until: end,
                    ..
                } => {
                    name = name.max(text::width(who) + NAME_GAP);
                    until = until.max(text::width(end));
                }
                GuestLine::Step { text: words, value } => {
                    step = step.max(text::width(words) + STEP_GAP);
                    value_width = value_width.max(text::width(value));
                }
                _ => {}
            }
        }
        Self {
            width,
            name,
            one_line: MARK_WIDTH * 2 + name + STATE_WIDTH + SINCE_WIDTH + until <= width,
            step: (step + value_width <= width).then_some(step),
        }
    }
}

/// The body: Swift's lines. What is above the first person stays in place, and the selected person
/// is kept in sight with their warnings.
#[must_use]
pub fn body(view: &View, width: u16) -> Body {
    let theme = view.theme;
    let given = view
        .state
        .guests
        .as_ref()
        .map_or(&[][..], |guests| guests.lines.as_slice());
    let columns = Columns::of(given, usize::from(width));
    let mut lines = Vec::new();
    let (mut focus, mut fixed) = (None, None);
    // Where the selected person starts, until the next person.
    let mut chosen = None;
    for line in given {
        let start = lines.len();
        if let GuestLine::Row { selected, .. } = line {
            fixed = fixed.or(Some(start));
            chosen = selected.then_some(start);
        }
        lines.extend(drawn(line, &columns, theme));
        if chosen.is_some_and(|first| lines.len() - first <= FOCUS_LINES) {
            focus = Some(lines.len().saturating_sub(1));
        }
    }
    Body {
        lines,
        wrap: false,
        focus,
        fixed: fixed.unwrap_or(0),
    }
}

fn drawn(line: &GuestLine, columns: &Columns, theme: Theme) -> Vec<Line<'static>> {
    let width = columns.width;
    match line {
        GuestLine::Heading { text } => vec![heading(text, width, theme)],
        GuestLine::Text { text } => wrapped(text, width, |piece| plain(piece, theme)),
        GuestLine::Muted { text } => wrapped(text, width, |piece| muted(piece, theme)),
        GuestLine::Notice { status, text } => notice(*status, text, width, theme),
        GuestLine::Row { .. } => person(line, columns, theme),
        GuestLine::Note { text } => wrapped(text, width.saturating_sub(NOTE_INDENT), |piece| {
            Line::from(Span::styled(
                format!("{}{piece}", " ".repeat(NOTE_INDENT)),
                theme.style(Role::Wait),
            ))
        }),
        GuestLine::Field {
            label,
            value,
            status,
            selected,
        } => {
            let role = if *selected {
                Role::Selected
            } else {
                Role::Text
            };
            field(label, value, *status, role, width, theme)
        }
        GuestLine::Step { text, value } => step(text, value, columns, theme),
        GuestLine::Value { text } => value_lines(text, 0, width, theme),
        GuestLine::Blank => vec![Line::default()],
    }
}

fn wrapped(text: &str, room: usize, styled: impl Fn(&str) -> Line<'static>) -> Vec<Line<'static>> {
    wrap_words(text, room)
        .iter()
        .map(|piece| styled(piece))
        .collect()
}

fn notice(status: Status, words: &str, width: usize, theme: Theme) -> Vec<Line<'static>> {
    let (glyph, role) = text::mark(status);
    wrap_words(words, width.saturating_sub(MARK_WIDTH))
        .into_iter()
        .enumerate()
        .map(|(position, piece)| {
            let mark = if position == 0 {
                theme.glyph(glyph)
            } else {
                " "
            };
            Line::from(vec![
                Span::styled(format!("{mark} "), theme.style(role)),
                Span::styled(piece, theme.style(Role::Text)),
            ])
        })
        .collect()
}

/// One person: on one line when everybody fits so, otherwise with their times on a second one.
fn person(line: &GuestLine, columns: &Columns, theme: Theme) -> Vec<Line<'static>> {
    let GuestLine::Row {
        selected,
        status,
        name,
        state,
        since,
        until,
    } = line
    else {
        return Vec::new();
    };
    let (_, role) = text::mark(*status);
    let mut first = chosen_line(pad(name, columns.name, theme), *selected, theme);
    let dot = Span::styled(format!("{} ", theme.glyph(Glyph::Dot)), theme.style(role));
    if MARK_WIDTH * 2 + columns.name + text::width(state) > columns.width {
        let doing = Line::from(vec![
            Span::raw(" ".repeat(NOTE_INDENT)),
            dot,
            Span::styled(state.clone(), theme.style(Role::Text)),
        ]);
        return vec![first, doing, times_line(since, until, theme)];
    }
    first.push_span(dot);
    if columns.one_line {
        first.push_span(Span::styled(
            pad(state, STATE_WIDTH, theme),
            theme.style(Role::Text),
        ));
        first.push_span(Span::styled(
            format!("{}{until}", pad(since, SINCE_WIDTH, theme)),
            theme.style(Role::Muted),
        ));
        return vec![first];
    }
    first.push_span(Span::styled(state.clone(), theme.style(Role::Text)));
    vec![first, times_line(since, until, theme)]
}

/// The line under a person, with the times they have.
fn times_line(since: &str, until: &str, theme: Theme) -> Line<'static> {
    let times = [since, until]
        .into_iter()
        .filter(|time| !time.is_empty())
        .collect::<Vec<_>>()
        .join(", ");
    muted(&format!("{}{times}", " ".repeat(NOTE_INDENT)), theme)
}

fn field(
    label: &str,
    value: &str,
    status: Option<Status>,
    role: Role,
    width: usize,
    theme: Theme,
) -> Vec<Line<'static>> {
    let Some(status) = status else {
        return field_lines(label, value, role, width, theme);
    };
    let dotted = format!("{} {value}", theme.glyph(Glyph::Dot));
    let mut lines = field_lines(label, &dotted, role, width, theme);
    // The dot takes the colour of its status; the words after it keep the field's.
    if let Some(piece) = lines.first_mut().and_then(|line| line.spans.pop()) {
        let words = piece.content.trim_start_matches(theme.glyph(Glyph::Dot));
        let (_, colour) = text::mark(status);
        if let Some(line) = lines.first_mut() {
            line.push_span(Span::styled(theme.glyph(Glyph::Dot), theme.style(colour)));
            line.push_span(Span::styled(words.to_owned(), piece.style));
        }
    }
    lines
}

/// An instruction, and its value beside it, or under it when the line is too short.
fn step(words: &str, value: &str, columns: &Columns, theme: Theme) -> Vec<Line<'static>> {
    if let Some(column) = columns.step {
        return vec![Line::from(vec![
            Span::styled(pad(words, column, theme), theme.style(Role::Text)),
            Span::styled(value.to_owned(), theme.style(Role::Code)),
        ])];
    }
    let mut lines = wrapped(words, columns.width, |piece| plain(piece, theme));
    lines.extend(value_lines(value, NOTE_INDENT, columns.width, theme));
    lines
}

/// The keys, as Swift names them.
#[must_use]
pub fn keys(state: &State) -> Vec<KeyHint<'_>> {
    state.guests.as_ref().map_or_else(Vec::new, |guests| {
        guests
            .keys
            .iter()
            .map(|hint| KeyHint::new(&hint.key, &hint.label, &hint.short))
            .collect()
    })
}
