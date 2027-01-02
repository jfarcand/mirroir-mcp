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
// ABOUTME: Setup step 4, "Start": the background agent, the relay tunnel and the certificate coming up.
// ABOUTME: Below them, the agent's own checks (Screen Recording, Accessibility, the phone); `o` opens a fix.

//! Setup step 4: the agent starting.

use ratatui::text::Line;

use crate::screens::checks::{check_lines, marked_row};
use crate::screens::text::{plain, row_line};
use crate::screens::{Body, View};

/// Columns of a row's detail before its note.
const DETAIL_WIDTH: usize = 32;

/// The body: the three rows, then the agent's checks, in `width` columns.
#[must_use]
pub fn body(view: &View, width: u16) -> Body {
    let theme = view.theme;
    let mut lines = vec![
        plain(
            "Starting mirroir in the background. It starts again each time you log in.",
            theme,
        ),
        Line::default(),
    ];
    if let Some(start) = &view.state.start {
        for row in [&start.agent, &start.tunnel, &start.certificate] {
            lines.push(row_line(row, DETAIL_WIDTH, theme));
        }
    }
    let checks = &view.state.checks;
    let marked = marked_row(view);
    let mut focus = None;
    if !checks.is_empty() {
        lines.push(Line::default());
        for (row, check) in checks.iter().enumerate() {
            if marked == Some(row) {
                focus = Some(lines.len());
            }
            lines.extend(check_lines(check, marked == Some(row), width, theme));
        }
    }
    Body {
        lines,
        wrap: true,
        focus,
        fixed: 0,
    }
}
