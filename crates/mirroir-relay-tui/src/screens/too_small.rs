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
// ABOUTME: The screen shown below 60x16: a request for a larger window, centred.
// ABOUTME: Only the quit keys work there; the last snapshot is drawn again once the window grows.

//! The "make this window larger" screen.

use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::text::Line;
use ratatui::widgets::{Paragraph, Wrap};

use crate::screens::{MIN_HEIGHT, MIN_WIDTH};
use crate::theme::{Role, Theme};

/// Draws the request for a larger window.
pub fn render(frame: &mut Frame, area: Rect, theme: Theme) {
    let lines = vec![
        Line::styled("Make this window larger", theme.style(Role::Accent)),
        Line::styled(
            format!("mirroir needs {MIN_WIDTH} x {MIN_HEIGHT}"),
            theme.style(Role::Muted),
        ),
        Line::styled("q quits", theme.style(Role::Muted)),
    ];
    let height = u16::try_from(lines.len())
        .unwrap_or(u16::MAX)
        .min(area.height);
    let top = area.y + (area.height - height) / 2;
    let centred = Rect::new(area.x, top, area.width, height);
    frame.render_widget(
        Paragraph::new(lines).centered().wrap(Wrap { trim: true }),
        centred,
    );
}
