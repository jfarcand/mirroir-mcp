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
// ABOUTME: The frame every screen shares: title, rail, body, message line and the key bar.
// ABOUTME: Each screen module builds its body as lines; this module lays them out and draws them.

//! The screens and the frame they share.

pub mod checks;
pub mod confirm;
pub mod connect;
pub mod details;
pub mod guests;
pub mod pair;
pub mod panel;
pub mod rail;
pub mod start;
pub mod terms;
pub mod text;
pub mod too_small;

use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::text::{Line, Span};
use ratatui::widgets::{Block, Paragraph, Wrap};

use crate::state::{MessageKind, Screen, State};
use crate::theme::{Glyph, Role, Theme};

/// Below this width the app asks for a larger window.
pub const MIN_WIDTH: u16 = 60;
/// Below this height the app asks for a larger window.
pub const MIN_HEIGHT: u16 = 16;
/// The rail's column, gap included.
const RAIL_WIDTH: u16 = 19;
/// The narrowest frame that keeps the rail beside a body wide enough for a full address.
const RAIL_MIN_WIDTH: u16 = 76;
/// The space between two keys in the key bar.
const KEY_GAP: &str = "   ";

/// What a screen draws from: the snapshot, the theme, the selection and the clock.
#[derive(Debug, Clone, Copy)]
pub struct View<'a> {
    /// The last snapshot Swift sent.
    pub state: &'a State,
    /// Colours and glyphs.
    pub theme: Theme,
    /// The selected row of the screen's list (checks with a fix, or the panel's rows); `None`
    /// when no row is selected.
    pub selection: Option<usize>,
    /// Whether the panel shows the selected row's details instead of its lists.
    pub details: bool,
    /// Seconds since the Unix epoch, for countdowns.
    pub now: u64,
}

/// A screen's body: its lines, whether they wrap, and the line to keep in sight.
#[derive(Debug, Default)]
pub struct Body {
    /// The lines.
    pub lines: Vec<Line<'static>>,
    /// Whether long lines wrap at words (prose) or are cut (columns).
    pub wrap: bool,
    /// The line that must stay visible when the body is taller than its area.
    pub focus: Option<usize>,
    /// How many lines at the top stay in place while the others scroll. Only for lines that do not wrap.
    pub fixed: usize,
}

/// One key of the key bar.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct KeyHint<'a> {
    /// The key's name.
    pub key: &'a str,
    /// What it does.
    pub label: &'a str,
    /// What it does, in a narrow window.
    pub short: &'a str,
}

impl<'a> KeyHint<'a> {
    /// A key with a long and a short label.
    #[must_use]
    pub const fn new(key: &'a str, label: &'a str, short: &'a str) -> Self {
        Self { key, label, short }
    }
}

/// Whether an area is too small to draw the screens.
#[must_use]
pub const fn is_too_small(area: Rect) -> bool {
    area.width < MIN_WIDTH || area.height < MIN_HEIGHT
}

/// Draws the snapshot into the whole frame.
pub fn render(frame: &mut Frame, view: &View) {
    let area = frame.area();
    let theme = view.theme;
    frame.render_widget(Block::new().style(theme.ground()), area);
    if is_too_small(area) {
        too_small::render(frame, area, theme);
        return;
    }
    let hints = key_hints(view);
    let block = Block::bordered()
        .border_set(theme.border())
        .border_style(theme.style(Role::Border))
        .title(title_left(view))
        .title_top(title_right(view, area.width).right_aligned())
        .title_bottom(key_bar(&hints, theme, area.width));
    let inner = block.inner(area);
    frame.render_widget(block, area);
    let inner = Rect::new(
        inner.x + 2,
        inner.y + 1,
        inner.width.saturating_sub(4),
        inner.height.saturating_sub(1),
    );
    let body_area = match &view.state.message {
        Some(message) if inner.height > 1 => {
            let row = Rect::new(inner.x, inner.y + inner.height - 1, inner.width, 1);
            let (glyph, role) = match message.kind {
                MessageKind::Error => (Glyph::Fail, Role::Fail),
                MessageKind::Info => (Glyph::Info, Role::Muted),
            };
            let line = Line::from(vec![
                Span::styled(format!("{} ", theme.glyph(glyph)), theme.style(role)),
                Span::styled(message.text.clone(), theme.style(role)),
            ]);
            frame.render_widget(Paragraph::new(line), row);
            Rect::new(
                inner.x,
                inner.y,
                inner.width,
                inner.height.saturating_sub(2),
            )
        }
        _ => inner,
    };
    render_body(frame, view, body_area, area.width >= RAIL_MIN_WIDTH);
}

fn render_body(frame: &mut Frame, view: &View, area: Rect, wide: bool) {
    let state = view.state;
    let show_rail = !is_running(state.screen) && !state.rail.is_empty();
    let mut content = area;
    let mut header = Vec::new();
    if show_rail && wide {
        let rail_area = Rect::new(area.x, area.y, RAIL_WIDTH.min(area.width), area.height);
        frame.render_widget(
            Paragraph::new(rail::lines(&state.rail, view.theme)),
            rail_area,
        );
        content = Rect::new(
            area.x + RAIL_WIDTH,
            area.y,
            area.width.saturating_sub(RAIL_WIDTH),
            area.height,
        );
    } else if show_rail {
        header.push(rail::step_line(&state.rail, view.theme));
        header.push(Line::default());
    }
    let body = screen_body(view, content.width);
    let wrap = body.wrap;
    let (mut lines, focus, fixed) = compact(header, body, content);
    let scroll = focus.map_or(0, |line| {
        let through = lines.get(..=line).unwrap_or(&lines);
        estimated_height(through, content.width, wrap).saturating_sub(usize::from(content.height))
    });
    // At least half of the area is left to the lines that scroll.
    let fixed = fixed.min(usize::from(content.height / 2));
    let paragraph = if wrap {
        Paragraph::new(lines)
            .scroll((u16::try_from(scroll).unwrap_or(u16::MAX), 0))
            .wrap(Wrap { trim: false })
    } else {
        let end = (fixed + scroll).min(lines.len());
        lines.drain(fixed.min(end)..end);
        Paragraph::new(lines)
    };
    frame.render_widget(paragraph, content);
}

/// Joins the header and the body; when they would overflow `area`, drops the blank lines, the
/// spacing that matters least in a small window. Returns the lines, the focus line's place and
/// how many lines at the top stay in place.
fn compact(
    header: Vec<Line<'static>>,
    body: Body,
    area: Rect,
) -> (Vec<Line<'static>>, Option<usize>, usize) {
    let mut lines = header;
    let offset = lines.len();
    lines.extend(body.lines);
    let focus = body.focus.map(|line| line + offset);
    let fixed = if body.fixed == 0 {
        0
    } else {
        body.fixed + offset
    };
    if estimated_height(&lines, area.width, body.wrap) <= usize::from(area.height) {
        return (lines, focus, fixed);
    }
    let mut kept = Vec::with_capacity(lines.len());
    let mut kept_focus = None;
    let mut kept_fixed = 0;
    for (position, line) in lines.into_iter().enumerate() {
        if focus == Some(position) {
            kept_focus = Some(kept.len());
        }
        if line.width() > 0 {
            kept.push(line);
            if position < fixed {
                kept_fixed = kept.len();
            }
        }
    }
    (kept, kept_focus, kept_fixed)
}

/// The rows `lines` take in `width` columns: a wrapped line takes the rows its words wrap to.
fn estimated_height(lines: &[Line], width: u16, wrap: bool) -> usize {
    lines
        .iter()
        .map(|line| {
            if wrap {
                let words: String = line
                    .spans
                    .iter()
                    .map(|span| span.content.as_ref())
                    .collect();
                text::wrap_words(&words, usize::from(width)).len()
            } else {
                1
            }
        })
        .sum()
}

fn screen_body(view: &View, width: u16) -> Body {
    match view.state.screen {
        Screen::Checks => checks::body(view, width),
        Screen::Pair => pair::body(view),
        Screen::Confirm => confirm::body(view),
        Screen::Terms => terms::body(view),
        Screen::Start => start::body(view, width),
        Screen::Connect => connect::body(view, width),
        Screen::Panel if view.details => details::body(view, width),
        Screen::Panel => panel::body(view, width),
        Screen::Guests => guests::body(view, width),
    }
}

fn key_hints<'a>(view: &View<'a>) -> Vec<KeyHint<'a>> {
    let state = view.state;
    match state.screen {
        Screen::Checks => checks::keys(state),
        Screen::Pair => pair::keys(state),
        Screen::Confirm => vec![
            KeyHint::new("y", "pair this Mac", "pair"),
            KeyHint::new("n", "cancel", "cancel"),
        ],
        Screen::Terms => vec![
            KeyHint::new("a", "I accept the terms", "accept"),
            KeyHint::new("t", "open the terms", "open"),
            KeyHint::new("esc", "quit", "quit"),
        ],
        Screen::Start => {
            let mut keys = checks::keys(state);
            keys.pop();
            keys.push(KeyHint::new("esc", "quit (mirroir keeps running)", "quit"));
            keys
        }
        Screen::Connect => vec![
            KeyHint::new("c", "copy the address", "copy"),
            KeyHint::new("esc", "quit", "quit"),
        ],
        Screen::Panel if view.details => details::keys(view),
        Screen::Panel => panel::keys(view),
        Screen::Guests => guests::keys(state),
    }
}

/// Whether a screen comes after setup: it has no rail, and its title names the Mac's host.
const fn is_running(screen: Screen) -> bool {
    matches!(screen, Screen::Panel | Screen::Guests)
}

fn title_left(view: &View) -> Line<'static> {
    let theme = view.theme;
    let name = if is_running(view.state.screen) {
        " mirroir "
    } else {
        " mirroir setup "
    };
    Line::from(vec![
        Span::styled(theme.rule(), theme.style(Role::Border)),
        Span::styled(name, theme.style(Role::Brand)),
    ])
}

fn title_right(view: &View, width: u16) -> Line<'static> {
    let theme = view.theme;
    let state = view.state;
    let label = if is_running(state.screen) {
        state
            .mcp_url
            .as_deref()
            .map_or_else(String::new, |url| text::host_of(url).to_owned())
    } else {
        state.version.clone().unwrap_or_default()
    };
    if label.is_empty() {
        return Line::default();
    }
    let room = usize::from(width / 2).saturating_sub(5);
    let label = text::truncate(&label, room, theme);
    Line::from(vec![
        Span::styled(format!(" {label} "), theme.style(Role::Muted)),
        Span::styled(theme.rule(), theme.style(Role::Border)),
    ])
}

/// The key bar: long labels when they fit; otherwise labels shorten one by one from the left,
/// then go one by one, so the last keys keep their words longest.
fn key_bar(hints: &[KeyHint], theme: Theme, width: u16) -> Line<'static> {
    let room = usize::from(width).saturating_sub(4);
    for dropped in 0..=hints.len() {
        // Labels are dropped only once all of them are short.
        let first = if dropped == 0 { 0 } else { hints.len() };
        for shortened in first..=hints.len() {
            let line = key_line(hints, theme, |position, hint| {
                if position < dropped {
                    ""
                } else if position < shortened {
                    hint.short
                } else {
                    hint.label
                }
            });
            if line.width() <= room {
                return line;
            }
        }
    }
    key_line(hints, theme, |_, _| "")
}

fn key_line(
    hints: &[KeyHint],
    theme: Theme,
    label: impl for<'h> Fn(usize, &KeyHint<'h>) -> &'h str,
) -> Line<'static> {
    let mut spans = vec![
        Span::styled(theme.rule(), theme.style(Role::Border)),
        Span::raw(" "),
    ];
    for (position, hint) in hints.iter().enumerate() {
        if position > 0 {
            spans.push(Span::raw(KEY_GAP));
        }
        let key = if hint.key == "updown" {
            theme.glyph(Glyph::UpDown)
        } else {
            hint.key
        };
        spans.push(Span::styled(key.to_owned(), theme.style(Role::Accent)));
        let text = label(position, hint);
        if !text.is_empty() {
            spans.push(Span::styled(format!(" {text}"), theme.style(Role::Muted)));
        }
    }
    spans.push(Span::raw(" "));
    Line::from(spans)
}
