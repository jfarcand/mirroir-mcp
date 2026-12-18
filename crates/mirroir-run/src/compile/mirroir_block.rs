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
// ABOUTME: Writes a scenario's `ios` block in mirroir-mcp's skill dialect — one step per line, as SkillParser reads it.
// ABOUTME: A step the dialect cannot express is refused by name; nothing is dropped or approximated.

use std::fmt::Write as _;
use std::ops::Range;
use std::path::Path;
use std::result::Result as StdResult;

use crate::error::Result;
use crate::ios_error::IosError;
use crate::parser::step::{MeasureArgs, SceneArgs, SkillStep};
use crate::parser::surface::step_kind;

/// Where mirroir-mcp's `scroll_to:` looks for its label: further down the
/// page. The dialect has no way to name another direction.
const MIRROIR_SCROLL_DIRECTION: &str = "down";

/// The scroll budget the runner grammar defaults to. mirroir-mcp applies its
/// own configured budget, so only the default crosses unchanged.
const DEFAULT_MAX_SCROLLS: u32 = 10;

/// Render the steps in `block` as a skill file `mirroir-mcp test` runs.
///
/// mirroir-mcp's parser reads one step per line, so every step is written on
/// one line in the shapes it parses: `tap: "Label"`, `wait_for: "Label"
/// timeout: 30`, `measure: { tap: "A", until: "B", max: 5, name: "n" }`,
/// `scene: { skill: "s", max_frames: 6, max_tokens: 150000, max_seconds: 60 }`,
/// and the opening `target: { kind: ios, app: "…" }`.
///
/// `scenario_dir` is the directory of the scenario file: a scene `decider:`
/// whose program is a relative path is resolved against it.
///
/// # Errors
///
/// [`IosError::NotExpressible`] for a step that uses a web-only option
/// (`last:`, `into:`, `contains:`, a per-step timeout on `tap:` / asserts), a
/// runner-side step, or a value the line format cannot carry intact.
///
/// [`IosError::NameNotExpressible`] for a scenario name the line format
/// cannot carry intact.
///
/// [`crate::scene_error::SceneError::DeciderPathNotUtf8`] for a decider
/// program that resolves to a path that is not UTF-8.
pub fn ios_block_yaml(
    name: &str,
    steps: &[SkillStep],
    block: Range<usize>,
    scenario_dir: &Path,
) -> Result<String> {
    let mut out = format!(
        "version: 1\nname: {}\nsteps:\n",
        quote_scalar(name).map_err(|reason| IosError::NameNotExpressible {
            name: name.to_owned(),
            reason,
        })?
    );
    for index in block {
        let Some(step) = steps.get(index) else {
            continue;
        };
        writeln!(out, "  - {}", step_line(index, step, scenario_dir)?)?;
    }
    Ok(out)
}

/// One step, as mirroir-mcp's parser reads it.
fn step_line(index: usize, step: &SkillStep, scenario_dir: &Path) -> Result<String> {
    let kind = step_kind(step);
    let refuse = |reason: &str| -> Result<String> {
        Err(IosError::NotExpressible {
            index,
            kind,
            reason: reason.to_owned(),
        }
        .into())
    };
    let q = |value: &str| scalar(index, kind, value);
    Ok(match step {
        SkillStep::Target(target) => match target.app.as_deref() {
            Some(app) => format!("target: {{ kind: ios, app: {} }}", q(app)?),
            None => "target: { kind: ios }".to_owned(),
        },
        SkillStep::Launch(app) => format!("launch: {}", q(app)?),
        SkillStep::Tap(args) => {
            if args.last || args.timeout_s.is_some() {
                return refuse("`last:` and a per-step `timeout_s:` are web-only options");
            }
            format!("tap: {}", q(&args.label)?)
        }
        SkillStep::Type(args) => {
            if args.into.is_some() || args.last || args.timeout_s.is_some() {
                return refuse(
                    "`into:`, `last:` and `timeout_s:` are web-only; type into the focused field",
                );
            }
            format!("type: {}", q(&args.text)?)
        }
        SkillStep::PressKey(args) if args.modifiers.is_empty() => {
            format!("press_key: {}", q(&args.key)?)
        }
        SkillStep::PressKey(args) => {
            let modifiers = args
                .modifiers
                .iter()
                .map(|m| q(m))
                .collect::<Result<Vec<_>>>()?;
            format!(
                "press_key: {} modifiers: [{}]",
                q(&args.key)?,
                modifiers.join(", ")
            )
        }
        SkillStep::Swipe(direction) => format!("swipe: {}", q(direction)?),
        SkillStep::WaitFor(args) => {
            if args.last {
                return refuse("`last:` is a web-only option");
            }
            match args.timeout_s {
                Some(seconds) => format!("wait_for: {} timeout: {seconds}", q(&args.label)?),
                None => format!("wait_for: {}", q(&args.label)?),
            }
        }
        SkillStep::AssertVisible(args) | SkillStep::AssertNotVisible(args) => {
            if args.contains.is_some() || args.last || args.timeout_s.is_some() {
                return refuse("`contains:`, `last:` and `timeout_s:` are web-only options");
            }
            format!("{kind}: {}", q(&args.label)?)
        }
        SkillStep::Screenshot(label) => format!("screenshot: {}", q(label)?),
        SkillStep::OpenUrl(url) => format!("open_url: {}", q(url)?),
        SkillStep::Home(_) => "home".to_owned(),
        SkillStep::Shake(_) => "shake".to_owned(),
        SkillStep::ResetApp(app) => format!("reset_app: {}", q(app)?),
        SkillStep::SetNetwork(mode) => format!("set_network: {}", q(mode)?),
        SkillStep::Remember(_) => {
            return refuse(
                "an AI-only step is one `mirroir-mcp test` cannot evaluate, so the block would fail on it",
            );
        }
        SkillStep::ScrollTo(args) => {
            if args.direction != MIRROIR_SCROLL_DIRECTION || args.max_scrolls != DEFAULT_MAX_SCROLLS
            {
                return refuse(
                    "mirroir-mcp scrolls down with its configured attempt budget; `direction:` and `max_scrolls:` cannot cross",
                );
            }
            format!("scroll_to: {}", q(&args.label)?)
        }
        SkillStep::LongPress(args) => match args.duration_ms {
            Some(ms) => format!("long_press: {} duration: {ms}", q(&args.label)?),
            None => format!("long_press: {}", q(&args.label)?),
        },
        SkillStep::Drag(args) => {
            format!(
                "drag: {{ from: {}, to: {} }}",
                comma_free(index, kind, &args.from)?,
                comma_free(index, kind, &args.to)?
            )
        }
        SkillStep::Measure(args) => measure_line(index, args)?,
        SkillStep::Scene(args) => scene_line(index, args, scenario_dir)?,
        SkillStep::Condition(_)
        | SkillStep::Spawn(_)
        | SkillStep::WaitPort(_)
        | SkillStep::Kill(_)
        | SkillStep::AssertLog(_)
        | SkillStep::AssertLogClean(_)
        | SkillStep::Judge(_)
        | SkillStep::Http(_)
        | SkillStep::Report(_)
        | SkillStep::CrossSurface(_) => {
            return refuse("a runner-side step never joins a device block");
        }
    })
}

/// `measure: { <verb>: "<value>", until: "…", max: N, name: "…" }`.
fn measure_line(index: usize, args: &MeasureArgs) -> Result<String> {
    let kind = "measure";
    let refuse = |reason: &str| -> Result<String> {
        Err(IosError::NotExpressible {
            index,
            kind,
            reason: reason.to_owned(),
        }
        .into())
    };
    let Some((verb, value)) = args.action.split_once(':') else {
        return refuse("`action:` is not in `verb:value` form");
    };
    let Some(until) = args.until.as_deref() else {
        return refuse("mirroir-mcp stops the clock on `until:`, which this measure omits");
    };
    let mut line = format!(
        "measure: {{ {}: {}, until: {}",
        verb.trim(),
        comma_free(index, kind, value.trim())?,
        comma_free(index, kind, until)?
    );
    if let Some(max) = args.max_seconds {
        write!(line, ", max: {max}")?;
    }
    write!(line, ", name: {} }}", comma_free(index, kind, &args.name)?)?;
    Ok(line)
}

/// `scene: { skill: "…", max_frames: N, max_tokens: N, max_seconds: N }` —
/// the budget flattened into the step's own map, which mirroir-mcp splits on
/// top-level commas without descending into a nested `{ … }`. A decider
/// follows as `decider: "…"`, its program resolved against `scenario_dir`.
fn scene_line(index: usize, args: &SceneArgs, scenario_dir: &Path) -> Result<String> {
    let budget = &args.budget;
    let mut line = format!(
        "scene: {{ skill: {}, max_frames: {}, max_tokens: {}, max_seconds: {}",
        comma_free(index, "scene", &args.skill)?,
        budget.frames,
        budget.tokens,
        budget.seconds
    );
    if let Some(decider) = &args.decider {
        let command = decider.resolved_against(scenario_dir)?;
        write!(
            line,
            ", decider: {}",
            double_quoted(index, "scene", &command)?
        )?;
    }
    line.push_str(" }");
    Ok(line)
}

/// `value` inside double quotes, verbatim. mirroir-mcp's map splitter keeps a
/// double-quoted value whole, commas included, and its quote stripper
/// unescapes nothing, so a value holding `"`, `\` or a line break is refused
/// rather than written as a line that reads back as something else.
fn double_quoted(index: usize, kind: &'static str, value: &str) -> Result<String> {
    if value.contains(['"', '\\', '\n', '\r']) {
        return Err(IosError::NotExpressible {
            index,
            kind,
            reason: format!(
                "`{value}` holds a double quote, a backslash or a line break, which mirroir-mcp's quoted value cannot carry"
            ),
        }
        .into());
    }
    Ok(format!("\"{value}\""))
}

/// Quote `value` as one scalar mirroir-mcp's parser reads back unchanged.
///
/// Its parser strips one pair of surrounding quotes and unescapes nothing, so
/// a value is double-quoted, single-quoted when it holds a double quote, and
/// refused when it holds both or a line break.
fn scalar(index: usize, kind: &'static str, value: &str) -> Result<String> {
    quote_scalar(value).map_err(|reason| {
        IosError::NotExpressible {
            index,
            kind,
            reason: reason.to_owned(),
        }
        .into()
    })
}

/// `value` quoted for mirroir-mcp's one-step-per-line dialect, or why it
/// cannot be.
fn quote_scalar(value: &str) -> StdResult<String, &'static str> {
    if value.contains('\n') {
        return Err("a value spanning lines cannot cross the one-step-per-line dialect");
    }
    match (value.contains('"'), value.contains('\'')) {
        (false, _) => Ok(format!("\"{value}\"")),
        (true, false) => Ok(format!("'{value}'")),
        (true, true) => Err("a value holding both quote characters cannot be quoted intact"),
    }
}

/// [`scalar`], for a value inside a `{ … }` map mirroir-mcp splits on commas.
fn comma_free(index: usize, kind: &'static str, value: &str) -> Result<String> {
    if value.contains(',') {
        return Err(IosError::NotExpressible {
            index,
            kind,
            reason: format!("`{value}` holds a comma, which mirroir-mcp's map parser splits on"),
        }
        .into());
    }
    scalar(index, kind, value)
}

#[cfg(test)]
#[path = "mirroir_block_tests.rs"]
mod tests;
