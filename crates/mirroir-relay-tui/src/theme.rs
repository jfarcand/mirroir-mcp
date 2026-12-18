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
// ABOUTME: Colours and glyphs: the mirroir.dev palette in truecolor, its nearest ANSI-16 colours, or mono.
// ABOUTME: Unicode glyphs on a UTF-8 locale, ASCII otherwise; detection reads injected env values.

//! Colours and glyphs.

use ratatui::style::{Color, Modifier, Style};
use ratatui::symbols::border::{ROUNDED, Set};

/// The mirroir.dev page ground (`--bg`).
const GROUND: Color = Color::Rgb(0x1a, 0x10, 0x08);
/// A selected row (`--bg-surface`).
const SURFACE: Color = Color::Rgb(0x2e, 0x1f, 0x0f);
/// Body text (`--text`).
const TEXT: Color = Color::Rgb(0xf5, 0xf0, 0xeb);
/// Secondary text (`--text-muted`).
const MUTED: Color = Color::Rgb(0xc8, 0xb8, 0xa0);
/// Frames and rules (`--border`).
const BORDER: Color = Color::Rgb(0x4a, 0x38, 0x28);
/// Values to copy (`--code-bg`).
const CODE_BG: Color = Color::Rgb(0x24, 0x1a, 0x0d);
/// Keys and the current step (`--accent`).
const ACCENT: Color = Color::Rgb(0x6e, 0xe7, 0xa0);
/// The brand mark in titles (`--brand`).
const BRAND: Color = Color::Rgb(0x4a, 0xde, 0x80);
/// A passing check.
const OK: Color = Color::Rgb(0x4a, 0xde, 0x80);
/// A failing check.
const FAIL: Color = Color::Rgb(0xf0, 0x93, 0x7a);
/// Something in progress.
const WAIT: Color = Color::Rgb(0xe8, 0xc0, 0x7a);

/// The border drawn when the locale is not UTF-8.
const ASCII_BORDER: Set<'static> = Set {
    top_left: "+",
    top_right: "+",
    bottom_left: "+",
    bottom_right: "+",
    vertical_left: "|",
    vertical_right: "|",
    horizontal_top: "-",
    horizontal_bottom: "-",
};

/// How colours are drawn.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ColorMode {
    /// 24-bit colour: the mirroir.dev palette itself, on its own ground.
    TrueColor,
    /// The nearest of the 16 ANSI colours, on the terminal's own ground.
    Ansi16,
    /// No colour at all (`NO_COLOR`): emphasis by bold, dim and reverse only.
    Mono,
}

/// Which glyphs are drawn.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GlyphSet {
    /// ✓ ✗ ◐ ● ○ ▶ and rounded borders.
    Unicode,
    /// Plain ASCII, for a locale that is not UTF-8.
    Ascii,
}

/// What a piece of text is, which decides its style.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Role {
    /// Body text.
    Text,
    /// Secondary text.
    Muted,
    /// Frames and rules.
    Border,
    /// A value to read or copy (a code, an address).
    Code,
    /// A key name in the key bar, or the current step.
    Accent,
    /// The app's name in the title.
    Brand,
    /// A passing check.
    Ok,
    /// A failing check or an error.
    Fail,
    /// Something in progress.
    Wait,
    /// The selected row.
    Selected,
}

/// A glyph with a Unicode and an ASCII form.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Glyph {
    /// A passing check.
    Ok,
    /// A failing check.
    Fail,
    /// Something in progress.
    Wait,
    /// A fact.
    Info,
    /// A status dot.
    Dot,
    /// The current step.
    Current,
    /// A step not reached.
    Todo,
    /// The selection marker.
    Pointer,
    /// A cut-off text.
    Ellipsis,
    /// A path separator ("Settings › Connectors").
    Chevron,
    /// The up and down keys.
    UpDown,
}

/// The colours and glyphs of one run.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Theme {
    /// How colours are drawn.
    pub colors: ColorMode,
    /// Which glyphs are drawn.
    pub glyphs: GlyphSet,
}

impl Theme {
    /// A theme with these modes.
    #[must_use]
    pub const fn new(colors: ColorMode, glyphs: GlyphSet) -> Self {
        Self { colors, glyphs }
    }

    /// Detects the theme from environment values read through `env`.
    ///
    /// `NO_COLOR` set and non-empty gives mono; otherwise `COLORTERM` of `truecolor` or `24bit`
    /// gives truecolor, anything else ANSI-16. The first non-empty of `LC_ALL`, `LC_CTYPE` and
    /// `LANG` decides the glyphs: Unicode when it names UTF-8, ASCII otherwise or when none is set.
    #[must_use]
    pub fn detect(env: impl Fn(&str) -> Option<String>) -> Self {
        let set = |name: &str| env(name).filter(|value| !value.is_empty());
        let colors = if set("NO_COLOR").is_some() {
            ColorMode::Mono
        } else if set("COLORTERM").is_some_and(|value| value == "truecolor" || value == "24bit") {
            ColorMode::TrueColor
        } else {
            ColorMode::Ansi16
        };
        let locale = ["LC_ALL", "LC_CTYPE", "LANG"].into_iter().find_map(set);
        let utf8 = locale.is_some_and(|value| {
            let upper = value.to_ascii_uppercase();
            upper.contains("UTF-8") || upper.contains("UTF8")
        });
        let glyphs = if utf8 {
            GlyphSet::Unicode
        } else {
            GlyphSet::Ascii
        };
        Self { colors, glyphs }
    }

    /// The style of the whole screen: the mirroir.dev ground in truecolor, the terminal's otherwise.
    #[must_use]
    pub fn ground(self) -> Style {
        match self.colors {
            ColorMode::TrueColor => Style::new().fg(TEXT).bg(GROUND),
            ColorMode::Ansi16 | ColorMode::Mono => Style::new(),
        }
    }

    /// The style of a role.
    #[must_use]
    pub fn style(self, role: Role) -> Style {
        match self.colors {
            ColorMode::TrueColor => truecolor(role),
            ColorMode::Ansi16 => ansi16(role),
            ColorMode::Mono => mono(role),
        }
    }

    /// The text of a glyph.
    #[must_use]
    pub const fn glyph(self, glyph: Glyph) -> &'static str {
        match self.glyphs {
            GlyphSet::Unicode => unicode_glyph(glyph),
            GlyphSet::Ascii => ascii_glyph(glyph),
        }
    }

    /// The border of frames and boxes.
    #[must_use]
    pub const fn border(self) -> Set<'static> {
        match self.glyphs {
            GlyphSet::Unicode => ROUNDED,
            GlyphSet::Ascii => ASCII_BORDER,
        }
    }

    /// The horizontal rule after a section heading.
    #[must_use]
    pub const fn rule(self) -> &'static str {
        match self.glyphs {
            GlyphSet::Unicode => "─",
            GlyphSet::Ascii => "-",
        }
    }
}

fn truecolor(role: Role) -> Style {
    let style = Style::new();
    match role {
        Role::Text => style.fg(TEXT),
        Role::Muted => style.fg(MUTED),
        Role::Border => style.fg(BORDER),
        Role::Code => style.fg(TEXT).bg(CODE_BG).add_modifier(Modifier::BOLD),
        Role::Accent => style.fg(ACCENT).add_modifier(Modifier::BOLD),
        Role::Brand => style.fg(BRAND).add_modifier(Modifier::BOLD),
        Role::Ok => style.fg(OK),
        Role::Fail => style.fg(FAIL),
        Role::Wait => style.fg(WAIT),
        Role::Selected => style.fg(TEXT).bg(SURFACE).add_modifier(Modifier::BOLD),
    }
}

/// The nearest ANSI colour by hue: a plain distance in RGB maps the greens to grey, so each role is
/// matched to the ANSI colour a reader names it by.
fn ansi16(role: Role) -> Style {
    let style = Style::new();
    match role {
        Role::Text => style.fg(Color::White),
        Role::Muted => style.fg(Color::Gray),
        Role::Border => style.fg(Color::DarkGray),
        Role::Code => style.fg(Color::White).add_modifier(Modifier::BOLD),
        Role::Accent => style.fg(Color::LightGreen).add_modifier(Modifier::BOLD),
        Role::Brand => style.fg(Color::Green).add_modifier(Modifier::BOLD),
        Role::Ok => style.fg(Color::Green),
        Role::Fail => style.fg(Color::LightRed),
        Role::Wait => style.fg(Color::Yellow),
        Role::Selected => style.add_modifier(Modifier::REVERSED),
    }
}

fn mono(role: Role) -> Style {
    let style = Style::new();
    match role {
        Role::Text | Role::Border | Role::Ok | Role::Wait => style,
        Role::Muted => style.add_modifier(Modifier::DIM),
        Role::Code | Role::Accent | Role::Brand | Role::Fail => style.add_modifier(Modifier::BOLD),
        Role::Selected => style.add_modifier(Modifier::REVERSED),
    }
}

const fn unicode_glyph(glyph: Glyph) -> &'static str {
    match glyph {
        Glyph::Ok => "✓",
        Glyph::Fail => "✗",
        Glyph::Wait => "◐",
        Glyph::Info => "·",
        Glyph::Dot | Glyph::Current => "●",
        Glyph::Todo => "○",
        Glyph::Pointer => "▶",
        Glyph::Ellipsis => "…",
        Glyph::Chevron => "›",
        Glyph::UpDown => "↑↓",
    }
}

const fn ascii_glyph(glyph: Glyph) -> &'static str {
    match glyph {
        Glyph::Ok => "+",
        Glyph::Fail => "x",
        Glyph::Wait => "~",
        Glyph::Info | Glyph::Todo => "-",
        Glyph::Dot => "*",
        Glyph::Current | Glyph::Pointer | Glyph::Chevron => ">",
        Glyph::Ellipsis => "...",
        Glyph::UpDown => "up/down",
    }
}
