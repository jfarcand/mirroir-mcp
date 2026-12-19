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
// ABOUTME: The setup rail: the five steps down the left, done, current or still to come.
// ABOUTME: A narrow window gets one "step n of m" line above the body instead.

//! The setup rail.

use ratatui::text::{Line, Span};

use crate::state::{RailStep, StepStatus};
use crate::theme::{Glyph, Role, Theme};

/// The rail's lines, one per step.
#[must_use]
pub fn lines(rail: &[RailStep], theme: Theme) -> Vec<Line<'static>> {
    rail.iter()
        .map(|step| {
            let (glyph, glyph_role, label_role) = match step.status {
                StepStatus::Done => (Glyph::Ok, Role::Ok, Role::Muted),
                StepStatus::Current => (Glyph::Current, Role::Accent, Role::Accent),
                StepStatus::Todo => (Glyph::Todo, Role::Border, Role::Muted),
            };
            Line::from(vec![
                Span::styled(format!("{} ", theme.glyph(glyph)), theme.style(glyph_role)),
                Span::styled(step.label.clone(), theme.style(label_role)),
            ])
        })
        .collect()
}

/// The current step as one line: `● Pair   step 2 of 5`.
#[must_use]
pub fn step_line(rail: &[RailStep], theme: Theme) -> Line<'static> {
    let Some(position) = rail
        .iter()
        .position(|step| step.status == StepStatus::Current)
    else {
        return Line::default();
    };
    let label = rail
        .get(position)
        .map_or_else(String::new, |step| step.label.clone());
    Line::from(vec![
        Span::styled(
            format!("{} ", theme.glyph(Glyph::Current)),
            theme.style(Role::Accent),
        ),
        Span::styled(label, theme.style(Role::Accent)),
        Span::styled(
            format!("   step {} of {}", position + 1, rail.len()),
            theme.style(Role::Muted),
        ),
    ])
}
