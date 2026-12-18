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
// ABOUTME: Compile a scenario into ONE Playwright `.spec.ts` + emit playwright.config.ts.
// ABOUTME: Runner-side steps are emitted as comments; their captures ride out on the mirroir-captures attachment.

use std::fmt::Write as _;
use std::time::Duration;

use crate::compile::error::PlaywrightError;
use crate::compile::playwright_emit::{emit_steps, js_string_literal};
use crate::compile::playwright_prelude::{ScenarioSource, emit_prelude};
use crate::compile::report::CAPTURES_ATTACHMENT;
use crate::error::Result;
use crate::parser::scenario::Scenario;
use crate::parser::step::{Browser, SkillStep};
use crate::replay_plan::ScenarioPlan;
use crate::step_budget::{DEFAULT_STEP_TIMEOUT_MS, block_budget};

/// Output of [`compile_scenario`].
///
/// `spec_ts` is the full TypeScript source of a Playwright spec file (one
/// `test()` per compiled scenario). `browsers` is the list of browsers the
/// emitted spec expects to be parametrized over — used by the
/// [`emit_playwright_config`] caller to drive `projects:`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PlaywrightSpec {
    /// Full TypeScript source body for the `.spec.ts` file.
    pub spec_ts: String,
    /// Browsers declared by the scenario's `target:` step (defaults to chrome).
    pub browsers: Vec<Browser>,
    /// The test's own timeout, emitted as `test.setTimeout`: what the web
    /// block's steps earn under [`block_budget`]. Playwright's default (30 s
    /// for the whole test) would cut off any scenario of more than a step.
    pub test_timeout: Duration,
}

/// Compile one scenario into a Playwright spec body.
///
/// Every web step of the scenario lands in a single `test()` — the runner
/// invokes Playwright once per scenario. Runner-side step variants (`spawn:`,
/// `http:`, `judge:`, …) are kept in the emitted spec as comments so a human
/// reader sees the full intent; at run time the Rust dispatcher executes them
/// as pre-hooks and post-hooks around the invocation.
///
/// Two of those runner-side steps need a value only the live page has:
/// `judge.response_selector` and `cross_surface.capture.selector`. Their text
/// is scraped at the step's own position in the flow and written into a
/// `captures` object, which the test attaches as
/// [`CAPTURES_ATTACHMENT`] — the channel the Rust post-hooks read it back from.
///
/// `plan` is the scenario's [`ScenarioPlan`] — the layer that decides whether
/// anything can execute the plan at all. The spec compiles its web block,
/// opened by the `target: { kind: web }` step the plan resolved; another
/// surface's block is named in a comment and never compiled. `source` names the
/// YAML the scenario was loaded from; it becomes the emitted file's provenance
/// header.
///
/// # Errors
///
/// * [`crate::compile::error::PlaywrightError::Unsupported`] when the scenario
///   carries a `measure:` whose `action` has no web equivalent.
/// * [`PlaywrightError::MultiBrowserCapture`] when the scenario runs in more
///   than one browser and declares a `judge:`, `cross_surface:` or `measure:`.
/// * [`crate::compile::error::PlaywrightError::Encode`] if a label, URL, or
///   name can't be encoded as a JS string literal.
/// * [`crate::error::RunnerError::Format`] for `std::fmt::Write` failure
///   (unreachable for `String` but typed for `?` propagation).
pub fn compile_scenario(
    scenario: &Scenario,
    plan: &ScenarioPlan,
    source: &ScenarioSource,
) -> Result<PlaywrightSpec> {
    let target = plan.web_target(&scenario.steps)?;
    let browsers = if target.browsers.is_empty() {
        vec![Browser::Chrome]
    } else {
        target.browsers.clone()
    };
    refuse_multi_browser_captures(scenario, &browsers)?;

    let mut body = String::new();
    emit_prelude(source, &mut body)?;

    let web_steps = plan
        .web()
        .and_then(|range| scenario.steps.get(range))
        .unwrap_or_default();
    let test_timeout = block_budget(web_steps, Duration::from_millis(DEFAULT_STEP_TIMEOUT_MS));

    let title = js_string_literal(&scenario.name, "scenario name")?;
    writeln!(body, "test({title}, async ({{ page }}) => {{")?;
    writeln!(body, "  test.setTimeout({});", test_timeout.as_millis())?;
    writeln!(
        body,
        "  const _captures = {{ metrics: {{}}, judge: {{}}, cross_surface: {{}}, page_errors: [], failed_requests: [] }};"
    )?;
    writeln!(body, "  _watch(page, _captures);")?;

    if let Some(url) = target.url.as_deref() {
        let lit = js_string_literal(url, "target.url")?;
        writeln!(body, "  await page.goto({lit});")?;
    }

    emit_steps(scenario, plan, &mut body)?;

    // Attached before the invariants are asserted, so a run that trips one
    // still carries every capture the post-hooks read.
    writeln!(
        body,
        "  await test.info().attach('{CAPTURES_ATTACHMENT}', {{ body: JSON.stringify(_captures), contentType: 'application/json' }});"
    )?;
    writeln!(
        body,
        "  expect(_captures.page_errors, 'uncaught page errors').toEqual([]);"
    )?;
    writeln!(
        body,
        "  expect(_captures.failed_requests, 'failed requests').toEqual([]);"
    )?;
    writeln!(body, "}});")?;

    Ok(PlaywrightSpec {
        spec_ts: body,
        browsers,
        test_timeout,
    })
}

/// Refuse a scenario that runs in several browsers and captures a value the
/// runner evaluates once: `judge`, `cross_surface` and `measure` read one
/// capture per key, so every browser but the last would go unchecked.
fn refuse_multi_browser_captures(scenario: &Scenario, browsers: &[Browser]) -> Result<()> {
    if browsers.len() < 2 {
        return Ok(());
    }
    let capturing = scenario.steps.iter().enumerate().find_map(|(index, step)| {
        let kind = match step {
            SkillStep::Judge(_) => "judge",
            SkillStep::CrossSurface(_) => "cross_surface",
            SkillStep::Measure(_) => "measure",
            _ => return None,
        };
        Some((index, kind))
    });
    let Some((index, step)) = capturing else {
        return Ok(());
    };
    let names: Vec<String> = browsers
        .iter()
        .map(|b| format!("{b:?}").to_lowercase())
        .collect();
    Err(PlaywrightError::MultiBrowserCapture {
        scenario: scenario.name.clone(),
        browsers: names.join(", "),
        index,
        step,
    }
    .into())
}

#[cfg(test)]
#[path = "playwright_tests.rs"]
mod tests;
