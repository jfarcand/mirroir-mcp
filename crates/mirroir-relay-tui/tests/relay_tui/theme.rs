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
// ABOUTME: Theme tests: mono draws no colour, ASCII draws no non-ASCII cell, on every frame and size.
// ABOUTME: Also the detection table over COLORTERM, NO_COLOR and the locale variables.

use mirroir_relay_tui::samples::{self, NOW, SCREENS};
use mirroir_relay_tui::state::{MessageKind, State};
use mirroir_relay_tui::theme::{ColorMode, GlyphSet, Theme};
use ratatui::style::Color;

use crate::common::{SIZES, TRUECOLOR, TestResult, cells, drawn};

/// Every sample with a message, so the message line is covered too.
fn every_frame() -> Vec<State> {
    samples::all(NOW)
        .into_iter()
        .map(|mut state| {
            state.message = Some(samples::message(MessageKind::Error, "The relay refused"));
            state
        })
        .collect()
}

#[test]
fn mono_draws_no_colour_on_any_frame() -> TestResult {
    let theme = Theme::new(ColorMode::Mono, GlyphSet::Unicode);
    for state in every_frame() {
        for (width, height) in SIZES.into_iter().chain([(30, 8)]) {
            let session = drawn(state.clone(), width, height, theme)?;
            for cell in cells(&session) {
                assert_eq!(
                    (cell.fg, cell.bg),
                    (Color::Reset, Color::Reset),
                    "{:?} {width}x{height}",
                    state.screen
                );
            }
        }
    }
    Ok(())
}

#[test]
fn ascii_draws_no_non_ascii_cell_on_any_frame() -> TestResult {
    let theme = Theme::new(ColorMode::Ansi16, GlyphSet::Ascii);
    for state in every_frame() {
        for (width, height) in SIZES.into_iter().chain([(30, 8)]) {
            let session = drawn(state.clone(), width, height, theme)?;
            for cell in cells(&session) {
                assert!(
                    cell.symbol().is_ascii(),
                    "{:?} {width}x{height}: `{}`",
                    state.screen,
                    cell.symbol()
                );
            }
        }
    }
    Ok(())
}

#[test]
fn ansi16_uses_no_rgb_colour() -> TestResult {
    let theme = Theme::new(ColorMode::Ansi16, GlyphSet::Unicode);
    for state in every_frame() {
        let session = drawn(state, 80, 24, theme)?;
        assert!(
            cells(&session).iter().all(
                |cell| !matches!(cell.fg, Color::Rgb(..)) && !matches!(cell.bg, Color::Rgb(..))
            )
        );
    }
    Ok(())
}

#[test]
fn truecolor_paints_the_mirroir_dev_ground() -> TestResult {
    for screen in SCREENS {
        let session = drawn(samples::sample(screen, NOW), 80, 24, TRUECOLOR)?;
        let ground = Color::Rgb(0x1a, 0x10, 0x08);
        let grounded = cells(&session)
            .iter()
            .filter(|cell| cell.bg == ground)
            .count();
        assert!(
            grounded > 80 * 24 / 2,
            "{screen:?}: {grounded} cells on the ground"
        );
    }
    Ok(())
}

/// Environment values by name.
type Env = &'static [(&'static str, &'static str)];

fn detect(pairs: Env) -> Theme {
    Theme::detect(|name| {
        pairs
            .iter()
            .find(|(key, _)| *key == name)
            .map(|(_, value)| (*value).to_owned())
    })
}

#[test]
fn detection_table() {
    let cases: [(Env, ColorMode, GlyphSet); 10] = [
        (&[], ColorMode::Ansi16, GlyphSet::Ascii),
        (
            &[("COLORTERM", "truecolor"), ("LANG", "en_US.UTF-8")],
            ColorMode::TrueColor,
            GlyphSet::Unicode,
        ),
        (
            &[("COLORTERM", "24bit"), ("LC_ALL", "fr_CA.utf8")],
            ColorMode::TrueColor,
            GlyphSet::Unicode,
        ),
        (
            &[("COLORTERM", "yes"), ("LANG", "C")],
            ColorMode::Ansi16,
            GlyphSet::Ascii,
        ),
        (
            &[("NO_COLOR", "1"), ("COLORTERM", "truecolor")],
            ColorMode::Mono,
            GlyphSet::Ascii,
        ),
        (
            &[("NO_COLOR", ""), ("COLORTERM", "truecolor")],
            ColorMode::TrueColor,
            GlyphSet::Ascii,
        ),
        (
            &[("LC_ALL", "C"), ("LANG", "en_US.UTF-8")],
            ColorMode::Ansi16,
            GlyphSet::Ascii,
        ),
        (
            &[("LC_ALL", ""), ("LC_CTYPE", "UTF-8")],
            ColorMode::Ansi16,
            GlyphSet::Unicode,
        ),
        (
            &[("LC_CTYPE", "en_US.ISO8859-1"), ("LANG", "en_US.UTF-8")],
            ColorMode::Ansi16,
            GlyphSet::Ascii,
        ),
        (
            &[("LANG", "ja_JP.UTF-8")],
            ColorMode::Ansi16,
            GlyphSet::Unicode,
        ),
    ];
    for (env, colors, glyphs) in cases {
        assert_eq!(detect(env), Theme::new(colors, glyphs), "{env:?}");
    }
}
