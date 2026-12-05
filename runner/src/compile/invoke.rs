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
// ABOUTME: Invoke `npx playwright test` against a compiled spec, ingest JSON reporter, return outcome.
// ABOUTME: The workspace persists under target/playwright/, so trace/video/screenshot outlive the run.

use std::env;
use std::ffi::OsStr;
use std::io;
use std::path::PathBuf;
use std::process::{Output, Stdio};
use std::time::Duration;

use tokio::fs;
use tokio::process::Command;
use tokio::time::timeout;
use tracing::{debug, info, warn};

use crate::compile::error::PlaywrightError;
use crate::compile::playwright::PlaywrightSpec;
use crate::compile::report::{ReporterOutcome, parse_report_body};
use crate::compile::report_error::ReportEngine;
use crate::compile::workspace::PlaywrightWorkspace;
use crate::error::Result;
use crate::subprocess::{GroupChild, drain, joined};

/// Maximum bytes of subprocess output kept for diagnostics.
const OUTPUT_TAIL_BYTES: usize = 4096;

/// What the invocation earns beyond its tests: `npx` resolving
/// `@playwright/test`, each browser launching, and the reporters writing.
const LAUNCH_ALLOWANCE: Duration = Duration::from_secs(300);

/// Driver for spawning a Playwright invocation.
///
/// Constructed once per scenario — the whole scenario compiles to a single
/// spec, so a scenario is exactly one [`Self::run`]. Reuses no state across
/// calls; every run owns the workspace directory it is handed.
pub struct PlaywrightRunner {
    npx: PathBuf,
    /// What the invocation earns beyond its tests; [`LAUNCH_ALLOWANCE`].
    launch_allowance: Duration,
}

impl PlaywrightRunner {
    /// Resolve `npx` from the process's `PATH` environment variable.
    ///
    /// # Errors
    ///
    /// [`PlaywrightError::NotInstalled`] when no `npx` is on `PATH`.
    pub fn from_env() -> Result<Self> {
        let path = env::var_os("PATH").unwrap_or_default();
        Self::from_path(&path)
    }

    /// Resolve `npx` from an explicit `PATH` string. Lets callers (and tests)
    /// supply a controlled search path without mutating the process env.
    ///
    /// # Errors
    ///
    /// [`PlaywrightError::NotInstalled`] when no `npx` is on `path`.
    pub fn from_path(path: &OsStr) -> Result<Self> {
        which_in(path, "npx")
            .map(|npx| Self {
                npx,
                launch_allowance: LAUNCH_ALLOWANCE,
            })
            .ok_or_else(|| PlaywrightError::NotInstalled.into())
    }

    /// Override the binary used as `npx`. Test-only — production callers go
    /// through [`Self::from_env`] / [`Self::from_path`].
    #[cfg(all(test, unix))]
    pub fn with_npx(npx: PathBuf) -> Self {
        Self {
            npx,
            launch_allowance: LAUNCH_ALLOWANCE,
        }
    }

    /// Shrink the launch allowance, so a test can watch the deadline fire.
    #[cfg(all(test, unix))]
    pub const fn with_launch_allowance(mut self, allowance: Duration) -> Self {
        self.launch_allowance = allowance;
        self
    }

    /// Write the workspace at `root`, invoke Playwright, and ingest the JSON
    /// reporter.
    ///
    /// The workspace directory is recreated empty on every call and left in
    /// place afterwards:
    /// the trace, video, screenshot, and HTML report Playwright writes for a
    /// failing test are the whole point of running it, and a tempdir would
    /// delete them at exactly the moment they became useful.
    ///
    /// # Errors
    ///
    /// * [`PlaywrightError::Workspace`] on workspace setup failure.
    /// * [`PlaywrightError::Invoke`] when npx exits non-zero AND no
    ///   `playwright-report.json` was produced.
    /// * [`PlaywrightError::Timeout`] when npx outlives the spec's test
    ///   timeout per browser plus the launch allowance; it is killed with its
    ///   process group.
    /// * Anything [`parse_report_body`] returns — a parse failure, per-test
    ///   failures, an empty report, or an undecodable captures attachment.
    pub async fn run(
        &self,
        spec: &PlaywrightSpec,
        target: &PlaywrightWorkspace,
    ) -> Result<ReporterOutcome> {
        target.materialize(&spec.spec_ts, &spec.browsers).await?;
        self.spawn_npx(target, invocation_budget(spec, self.launch_allowance))
            .await?;
        let report_path = target.report_path();
        let path = report_path.display().to_string();
        let body = fs::read_to_string(&report_path).await.map_err(|source| {
            PlaywrightError::Workspace {
                context: format!("read {path}"),
                source,
            }
        })?;
        parse_report_body(ReportEngine::Playwright, &path, &body)
    }

    async fn spawn_npx(&self, workspace: &PlaywrightWorkspace, budget: Duration) -> Result<()> {
        let mut cmd = Command::new(&self.npx);
        cmd.arg("-p")
            .arg("@playwright/test")
            .arg("playwright")
            .arg("test")
            .arg("--config")
            .arg(workspace.config_path())
            .arg(workspace.spec_path())
            .current_dir(&workspace.dir)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        debug!(npx = %self.npx.display(), workspace = %workspace.dir.display(), ?budget, "spawning playwright");

        // `npx` leads its own process group, so the deadline, an error path
        // or Ctrl-C reaches the node process and every browser it launched.
        let mut child = match GroupChild::spawn("playwright", &mut cmd) {
            Ok(child) => child,
            Err(err) if err.kind() == io::ErrorKind::NotFound => {
                return Err(PlaywrightError::NotInstalled.into());
            }
            Err(source) => {
                return Err(PlaywrightError::Workspace {
                    context: "spawn npx playwright test".to_owned(),
                    source,
                }
                .into());
            }
        };
        let stdout = drain(child.child_mut().stdout.take());
        let stderr = drain(child.child_mut().stderr.take());
        let Ok(waited) = timeout(budget, child.wait()).await else {
            if let Err(error) = child.kill().await {
                warn!(%error, "playwright did not die on SIGKILL");
            }
            drop(child);
            return Err(PlaywrightError::Timeout {
                budget,
                stdout_tail: tail(&joined(stdout).await),
                stderr_tail: tail(&joined(stderr).await),
            }
            .into());
        };
        let status = waited.map_err(|source| PlaywrightError::Workspace {
            context: "wait for npx playwright test".to_owned(),
            source,
        })?;
        // A browser or server the test left behind goes with the group, and
        // with it every holder of the output pipes.
        drop(child);
        let output = Output {
            status,
            stdout: joined(stdout).await,
            stderr: joined(stderr).await,
        };

        // Playwright narrates itself on stdout and reports config / install
        // failures on stderr. Both are kept, not counted: a byte count tells a
        // reader nothing about why the invocation went the way it did.
        let stdout_tail = tail(&output.stdout);
        let stderr_tail = tail(&output.stderr);
        if output.status.success() {
            info!(status = ?output.status.code(), "playwright invocation finished");
            debug!(stdout = %stdout_tail, stderr = %stderr_tail, "playwright output");
        } else {
            warn!(
                status = ?output.status.code(),
                stdout = %stdout_tail,
                stderr = %stderr_tail,
                "playwright invocation exited non-zero"
            );
        }

        // Defer exit-code interpretation to the reporter ingest: when the JSON
        // report has structured failure detail, `TestFailures` names the
        // locator that failed and the raw exit code adds nothing. The ingest
        // still errors on an empty report, which catches config errors and
        // other non-test failure paths.
        if !output.status.success() && !workspace.report_path().exists() {
            return Err(PlaywrightError::Invoke {
                status: output.status.code(),
                stdout_tail,
                stderr_tail,
            }
            .into());
        }
        Ok(())
    }
}

/// How long one invocation may run: the spec's test timeout once per browser
/// project, since the projects run one after another, plus `launch_allowance`.
fn invocation_budget(spec: &PlaywrightSpec, launch_allowance: Duration) -> Duration {
    let projects = u32::try_from(spec.browsers.len().max(1)).unwrap_or(u32::MAX);
    spec.test_timeout
        .saturating_mul(projects)
        .saturating_add(launch_allowance)
}

/// Keep the last [`OUTPUT_TAIL_BYTES`] of a subprocess stream, lossily decoded.
pub fn tail(buf: &[u8]) -> String {
    let slice = if buf.len() <= OUTPUT_TAIL_BYTES {
        buf
    } else {
        &buf[buf.len() - OUTPUT_TAIL_BYTES..]
    };
    String::from_utf8_lossy(slice).into_owned()
}

/// Minimal `which` — walk `path`, return the first directory containing an
/// executable of `name`. Returns `None` when no such file exists.
pub fn which_in(path: &OsStr, name: &str) -> Option<PathBuf> {
    for dir in env::split_paths(path) {
        let candidate = dir.join(name);
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    None
}

// Unix only: the tests plant `#!/bin/sh` stand-ins for the binaries they drive.
#[cfg(all(test, unix))]
#[path = "invoke_tests.rs"]
mod tests;
