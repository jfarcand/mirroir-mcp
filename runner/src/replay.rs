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
// ABOUTME: Scenario replay orchestration — loads scenarios, dispatches steps, aggregates verdicts.
// ABOUTME: Both `--run-scenario <file>` and `--sample <dir>` modes funnel through `run_scenario_with_context`.

use std::env;
use std::path::{Path, PathBuf};

use tracing::{info, warn};

use crate::compile::captures::RunCaptures;
use crate::compile::invoke::PlaywrightRunner;
use crate::compile::playwright::compile_scenario;
use crate::compile::playwright_prelude::ScenarioSource;
use crate::compile::workspace::{PlaywrightWorkspace, path_stem};
use crate::error::{Result, RunnerError};
use crate::oracle::baseline::{BaselineMode, load_baseline, record_baseline};
use crate::oracle::drift_log::append_findings;
use crate::oracle::drift_session::DriftSession;
use crate::oracle::thresholds::{ThresholdSearch, load_policy};
use crate::parser::scenario::{Scenario, load_scenario_with_extras};
use crate::parser::step::CaptureSurface;
use crate::parser::surface::step_kind;
use crate::replay_context::{ReplayRoots, SampleContext};
use crate::replay_dispatch::verify_measures;
use crate::replay_ios::{IosBlock, promote_reference, run_ios_block};
use crate::replay_plan::{ScenarioPlan, Segment};
use crate::replay_step::{StepDispatch, StepVerdict, dispatch_step};
use crate::target::http::HttpClient;
use crate::target::process::ProcessRegistry;
use crate::verdict::RunVerdict;

/// Execute one scenario end-to-end.
///
/// The scenario's [`ScenarioPlan`] runs in file order:
/// - runner-side steps run as **hooks** in Rust (`spawn:`, `http:`, `judge:`,
///   `kill:`, …);
/// - a `web` block compiles into one spec and runs in one `npx playwright
///   test`; an `ios` block is written in mirroir-mcp's dialect and runs in one
///   `mirroir-mcp test`. Each attaches the values only its surface has
///   (`measure:` latencies, `judge:` response text, `cross_surface:` captures);
/// - a hook after a block reads everything the blocks before it attached.
///
/// A scenario in which no step ever reports [`StepVerdict::Evaluated`]
/// checked nothing about the system under test and fails with
/// [`RunnerError::ScenarioNothingEvaluated`] — a run that evaluated nothing is
/// not a pass, whatever the individual steps logged.
///
/// Every judge score, judged response, and `measure:` latency the run observes
/// is compared against `.harness/last-green.json`. A run whose assertions all
/// held but whose observations moved past their resolved thresholds returns
/// [`RunVerdict::Drift`], appends its candidates to `.harness/drift-log.md`,
/// and leaves the baseline untouched for a human to review. A clean run
/// records what it saw as the next baseline.
///
/// An `ios` block's screens are compared against the scenario's
/// `<scenario>.compiled.json` the same way: a screen whose structural texts
/// moved below the `fingerprint_similarity` floor, a screen on one side only,
/// or a scenario edited since the reference was recorded is a drift
/// candidate. With no reference yet, or under `accept`, the block records
/// one, and a run that records baselines writes it next to the scenario.
///
/// # Errors
///
/// Any error returned by the dispatched step variants propagates verbatim,
/// plus [`RunnerError::BlockNotContiguous`] for a scenario whose device steps
/// are split, [`RunnerError::ScenarioNothingEvaluated`] for a scenario that
/// evaluated nothing, and
/// [`crate::oracle::error::OracleError::ThresholdUnspecified`] when a drift
/// comparison is due and no layer declares that metric's threshold.
pub async fn run_scenario_with_context(
    path: &Path,
    context: Option<SampleContext<'_>>,
    shared_processes: Option<&mut ProcessRegistry>,
    roots: ReplayRoots<'_>,
) -> Result<RunVerdict> {
    let extras: Vec<(&str, String)> = context.map_or_else(Vec::new, |ctx| {
        vec![("MIRROIR_SAMPLE_DIR", ctx.sample_dir.display().to_string())]
    });
    let scenario = load_scenario_with_extras(path, &extras)?;
    let plan = ScenarioPlan::build(&scenario.steps)?;
    let review_root = review_root()?;
    let policy = load_policy(
        scenario.drift,
        &ThresholdSearch {
            sample_dir: context.map(|ctx| ctx.sample_dir),
            skills_root: roots.skills,
            cwd: Some(&review_root),
            home: env::var_os("HOME").map(PathBuf::from).as_deref(),
        },
    )?;
    // In accept mode nothing is loaded to compare against: the run's own
    // observations become the baseline, so there is no comparison to make and
    // no threshold to resolve.
    let previous = match roots.baselines {
        BaselineMode::Compare => load_baseline(&review_root, &scenario.name)?,
        BaselineMode::Accept => None,
    };
    let mut drift = DriftSession::new(policy, previous);

    let mut local_processes = ProcessRegistry::default();
    let http = HttpClient::new()?;
    let session_shared = shared_processes.is_some();
    let processes: &mut ProcessRegistry = shared_processes.unwrap_or(&mut local_processes);
    let dispatch = StepDispatch {
        scenario_name: &scenario.name,
        context,
        session_shared,
        baselines: roots.baselines,
    };
    let mut counters = Counters::default();

    info!(
        file = %path.display(),
        name = %scenario.name,
        steps = scenario.steps.len(),
        with_sample = context.is_some(),
        session_shared,
        "scenario run starting"
    );

    let sample_name = context.map(|ctx| path_stem(ctx.sample_dir));
    let mut captures = RunCaptures::default();
    let mut pending_reference = None;
    for segment in plan.segments() {
        let (surface, range) = match segment {
            Segment::Hook(index) => {
                let index = *index;
                if let Some(step) = scenario.steps.get(index) {
                    info!(index, kind = step_kind(step), "dispatching step");
                    let verdict = dispatch_step(
                        index, step, &dispatch, processes, &http, &captures, &mut drift,
                    )
                    .await?;
                    if matches!(verdict, StepVerdict::Evaluated) {
                        counters.evaluated += 1;
                    }
                }
                continue;
            }
            Segment::Block { surface, range } => (*surface, range.clone()),
        };
        let block_captures = match surface {
            CaptureSurface::Web => {
                let workspace = PlaywrightWorkspace::for_scenario(
                    &review_root,
                    sample_name.as_deref(),
                    &path_stem(path),
                );
                let source = ScenarioSource::read(path)?;
                run_web_block(&scenario, &plan, &source, range.len(), &workspace).await?
            }
            CaptureSurface::Ios => {
                let dir = PlaywrightWorkspace::ios_block_dir(
                    &review_root,
                    sample_name.as_deref(),
                    &path_stem(path),
                );
                let block = IosBlock {
                    scenario: &scenario,
                    block: range.clone(),
                    dir: &dir,
                    scenario_path: path,
                    mode: roots.baselines,
                    skills: roots.skills,
                };
                let (block_captures, recorded) = run_ios_block(block, &mut drift).await?;
                pending_reference = recorded;
                block_captures
            }
        };
        counters.evaluated += range.len();
        verify_measures(&scenario.steps[range], &block_captures, &mut drift)?;
        captures.merge(block_captures);
    }

    if counters.evaluated == 0 {
        return Err(RunnerError::ScenarioNothingEvaluated {
            scenario: scenario.name.clone(),
            steps: scenario.steps.len(),
        });
    }

    let verdict = drift.verdict();
    match (verdict, roots.baselines) {
        // A drifted run leaves the baseline alone: moving it is a human's call,
        // and `mirroir-run accept` is where that call is made.
        (RunVerdict::Drift, BaselineMode::Compare) => {
            append_findings(&review_root, &scenario.name, drift.findings())?;
            for finding in drift.findings() {
                warn!(scenario = %scenario.name, drift = %finding.summary(), "drift candidate");
            }
        }
        (RunVerdict::Pass | RunVerdict::Drift, BaselineMode::Accept)
        | (RunVerdict::Pass, BaselineMode::Compare) => {
            record_baseline(&review_root, &scenario.name, &drift.into_observed())?;
            if let Some(pending) = &pending_reference {
                promote_reference(pending)?;
            }
        }
    }

    info!(
        file = %path.display(),
        name = %scenario.name,
        evaluated = counters.evaluated,
        verdict = %verdict,
        "scenario run completed"
    );
    Ok(verdict)
}

/// The directory the runner keeps `.harness/` under: where it was invoked from.
fn review_root() -> Result<PathBuf> {
    env::current_dir().map_err(|source| RunnerError::Io {
        context: "resolve the current directory for the .harness review artifacts".to_owned(),
        source,
    })
}

/// Convenience: run a single scenario with no sample context. Used by
/// `mirroir-run --run-scenario <file>`.
///
/// # Errors
///
/// Same as [`run_scenario_with_context`].
pub async fn run_scenario(path: &Path, roots: ReplayRoots<'_>) -> Result<RunVerdict> {
    run_scenario_with_context(path, None, None, roots).await
}

/// What the scenario's steps contributed to its verdict.
#[derive(Debug, Default, Clone, Copy)]
struct Counters {
    evaluated: usize,
}

/// Compile the scenario to a single Playwright spec, invoke it once in
/// `workspace`, and return what the run attached for the post-hooks.
///
/// The workspace survives the call: the trace, video, screenshot, and HTML
/// report a failing test leaves behind are the artifacts the debugging loop
/// opens, and the path is logged so a reader can find them.
async fn run_web_block(
    scenario: &Scenario,
    plan: &ScenarioPlan,
    source: &ScenarioSource,
    web_steps: usize,
    workspace: &PlaywrightWorkspace,
) -> Result<RunCaptures> {
    let spec = compile_scenario(scenario, plan, source)?;
    let runner = PlaywrightRunner::from_env()?;
    info!(
        web_steps,
        browsers = ?spec.browsers,
        workspace = %workspace.dir.display(),
        "dispatching the scenario's web block to Playwright"
    );
    let outcome = runner.run(&spec, workspace).await?;
    if !outcome.captures.page_errors.is_empty() || !outcome.captures.failed_requests.is_empty() {
        warn!(
            page_errors = ?outcome.captures.page_errors,
            failed_requests = ?outcome.captures.failed_requests,
            "the page reported errors during the run"
        );
    }
    info!(
        passed = outcome.verdict.passed,
        failed = outcome.verdict.failed,
        skipped = outcome.verdict.skipped,
        flaky = outcome.verdict.flaky,
        metrics = outcome.captures.metrics.len(),
        judge_captures = outcome.captures.judge.len(),
        cross_surface_captures = outcome.captures.cross_surface.len(),
        workspace = %workspace.dir.display(),
        "playwright invocation completed"
    );
    Ok(outcome.captures)
}
