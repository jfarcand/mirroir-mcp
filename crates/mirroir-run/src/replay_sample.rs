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
// ABOUTME: `--sample <dir>` session machinery — SAMPLE.md selection, shared boot, spawn-arg resolution.
// ABOUTME: Drives each selected scenario through `run_scenario_with_context` with manifest context active.

use std::collections::HashMap;
use std::error::Error as StdError;
use std::path::Path;

use tracing::{error, info};

use crate::baseline_coverage::ensure_ios_baselines_are_referenced;
use crate::error::{Result, RunnerError, chain};
use crate::parser::sample::{DEFAULT_BOOT_READY_TIMEOUT_S, SampleManifest, load_sample_manifest};
use crate::parser::scenario::load_scenario_with_extras;
use crate::parser::scenario_set::ScenarioSet;
use crate::parser::step::{KillArgs, PortState, SpawnArgs, WaitPortArgs};
use crate::replay::run_scenario_with_context;
use crate::replay_context::{ReplayRoots, SESSION_BOOT_ID, SampleContext};
use crate::scenario_set::select_scenarios;
use crate::target::process::ProcessRegistry;
use crate::verdict::RunVerdict;

/// Implements `mirroir-run --sample <dir>`.
///
/// Loads `<dir>/SAMPLE.md`, picks the scenario list for `set`, and drives
/// each scenario through [`run_scenario_with_context`] with manifest context
/// active. Aggregates verdicts; returns [`RunnerError::SampleScenarioFailures`]
/// when at least one scenario reported FAIL, and [`RunVerdict::Drift`] when
/// none failed and at least one drifted — a sample that drifted is not a
/// failure, and it is not a clean pass either.
///
/// # Errors
///
/// * Anything [`load_sample_manifest`] returns.
/// * Anything [`select_scenarios`] returns — a set that drives none of the
///   sample's scenarios is refused here rather than replayed as a pass over
///   nothing.
/// * Anything [`ensure_ios_baselines_are_referenced`] returns — a captured
///   surface committed under `baselines/` that no declared scenario compares
///   is refused before the session boots, and so is a selected scenario that
///   will not parse, since the guard reads it to answer that question.
/// * [`RunnerError::SampleScenarioFailures`] when one or more scenarios failed;
///   it counts the inconclusive ones, so a sample whose every failure was an
///   inconclusive scene exits 66 rather than 1.
pub async fn run_sample(
    sample_dir: &Path,
    set: ScenarioSet,
    roots: ReplayRoots<'_>,
) -> Result<RunVerdict> {
    let sample_md_path = sample_dir.join("SAMPLE.md");
    let manifest = load_sample_manifest(&sample_md_path)?;
    info!(
        dir = %sample_dir.display(),
        name = ?manifest.name,
        must_pass = manifest.session.scenarios.must_pass.len(),
        nice_to_pass = manifest.session.scenarios.nice_to_pass.len(),
        boot_once = manifest.session.boot_once,
        "sample run starting"
    );

    let selected = select_scenarios(sample_dir, &manifest, set)?;
    ensure_ios_baselines_are_referenced(sample_dir, &manifest, set, &selected)?;
    let context = SampleContext {
        sample_dir,
        manifest: &manifest,
    };

    let mut session: Option<ProcessRegistry> = if manifest.session.boot_once {
        Some(boot_session(sample_dir, &manifest).await?)
    } else {
        None
    };

    let mut failed = 0usize;
    let mut inconclusive = 0usize;
    let mut verdict = RunVerdict::Pass;
    let mut first_error: Option<String> = None;
    let total = selected.len();
    for scenario_rel in selected {
        let resolved = sample_dir.join(&scenario_rel);
        info!(scenario = %scenario_rel.display(), "running scenario");
        let outcome = if manifest.session.boot_once && requires_clean_boot(&resolved, sample_dir) {
            // The shared server is stopped first, so the scenario's own boot
            // can take its port, and is booted again for the scenarios after.
            if let Some(shared) = session.take() {
                tear_down(shared).await;
            }
            info!(scenario = %scenario_rel.display(), "booting a clean session for this scenario");
            let mut clean = boot_session(sample_dir, &manifest).await?;
            let outcome =
                run_scenario_with_context(&resolved, Some(context), Some(&mut clean), roots).await;
            tear_down(clean).await;
            outcome
        } else {
            if manifest.session.boot_once && session.is_none() {
                session = Some(boot_session(sample_dir, &manifest).await?);
            }
            run_scenario_with_context(&resolved, Some(context), session.as_mut(), roots).await
        };
        match outcome {
            Ok(scenario_verdict) => {
                verdict = verdict.merge(scenario_verdict);
                info!(
                    scenario = %scenario_rel.display(),
                    verdict = %scenario_verdict,
                    "scenario completed"
                );
            }
            Err(err) => {
                let message = format!("{}: {}", scenario_rel.display(), chain(&err));
                error!(
                    scenario = %scenario_rel.display(),
                    error = &err as &dyn StdError,
                    "scenario failed"
                );
                first_error.get_or_insert(message);
                failed += 1;
                if err.is_inconclusive() {
                    inconclusive += 1;
                }
            }
        }
    }

    if let Some(shared) = session.take() {
        tear_down(shared).await;
    }

    if failed == 0 {
        info!(dir = %sample_dir.display(), total, verdict = %verdict, "sample run completed");
        Ok(verdict)
    } else {
        Err(RunnerError::SampleScenarioFailures {
            failed,
            inconclusive,
            total,
            first_error: first_error.unwrap_or_else(|| "no failure detail recorded".to_owned()),
        })
    }
}

/// Seconds a session boot gets at teardown, first to exit on its own and
/// then between SIGTERM and SIGKILL.
const SESSION_TEARDOWN_GRACE_S: u32 = 3;

/// Whether the scenario at `path` declares `requires_clean_boot: true`. A
/// scenario that will not load answers false here; its run reports why.
fn requires_clean_boot(path: &Path, sample_dir: &Path) -> bool {
    let extras = [("MIRROIR_SAMPLE_DIR", sample_dir.display().to_string())];
    load_scenario_with_extras(path, &extras).is_ok_and(|scenario| scenario.requires_clean_boot)
}

/// Stop a session boot, logging a teardown that fails.
async fn tear_down(mut registry: ProcessRegistry) {
    let kill_args = KillArgs {
        id: SESSION_BOOT_ID.to_owned(),
        grace_s: SESSION_TEARDOWN_GRACE_S,
        cleanup: None,
    };
    if let Err(err) = registry.kill_process(&kill_args).await {
        error!(
            error = &err as &dyn StdError,
            "session boot teardown failed"
        );
    }
}

async fn boot_session(sample_dir: &Path, manifest: &SampleManifest) -> Result<ProcessRegistry> {
    let mut registry = ProcessRegistry::default();
    let mut env = HashMap::new();
    env.clone_from(&manifest.session.boot.env);
    let cwd = manifest
        .session
        .boot
        .cwd
        .as_ref()
        .map(|rel| sample_dir.join(rel).display().to_string());
    let args = SpawnArgs {
        id: SESSION_BOOT_ID.to_owned(),
        from: Some("SAMPLE.md".to_owned()),
        command: Some(manifest.session.boot.command.clone()),
        cwd,
        env,
        timeout_s: None,
        expect_exit: None,
        capture_stdout: None,
    };
    info!(
        id = SESSION_BOOT_ID,
        command = %manifest.session.boot.command,
        "booting shared session subprocess"
    );
    registry.spawn(&args).await?;

    if let Some(port) = manifest.session.boot_ready_port {
        let timeout_s = manifest
            .session
            .boot_ready_timeout_s
            .unwrap_or(DEFAULT_BOOT_READY_TIMEOUT_S);
        info!(port, timeout_s, "waiting for session boot ready port");
        registry
            .wait_port(&WaitPortArgs {
                port,
                timeout_s,
                expect: PortState::Open,
            })
            .await?;
    }

    Ok(registry)
}

#[cfg(test)]
#[path = "replay_sample_clean_boot_tests.rs"]
mod clean_boot_tests;
