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
// ABOUTME: Tests for the Playwright invocation: the reporter run it parses, the deadline that kills
// ABOUTME: an invocation past its budget, and the workspace it leaves behind.

use std::error::Error as StdError;
use std::os::unix::fs::PermissionsExt;
use std::result::Result as StdResult;

use std::path::Path;

use tempfile::TempDir;
use tokio::time::Instant;

use super::*;
use crate::compile::report_error::ReportError;
use crate::error::RunnerError;
use crate::parser::step::Browser;

type TestResult = StdResult<(), Box<dyn StdError>>;

fn workspace(scratch: &Path) -> PlaywrightWorkspace {
    PlaywrightWorkspace::for_scenario(scratch, None, "unit")
}

fn sample_spec() -> PlaywrightSpec {
    PlaywrightSpec {
        spec_ts: "// stub\ntest('s', async () => {});\n".to_owned(),
        browsers: vec![Browser::Chrome],
        test_timeout: Duration::from_secs(30),
    }
}

/// Build a stub `npx` shell script that writes a canned JSON report to
/// the workspace's expected path and returns the requested exit code.
async fn make_stub_npx(
    dir: &Path,
    canned_json: &str,
    exit_code: i32,
) -> StdResult<PathBuf, Box<dyn StdError>> {
    let json_path = dir.join("canned-report.json");
    fs::write(&json_path, canned_json).await?;
    let script_path = dir.join("fake-npx");
    // We don't know the workspace cwd at script-write time; the script
    // shells out via $PWD which Command sets via current_dir().
    let script = format!(
        "#!/bin/sh\n\
             cp '{}' \"$PWD/playwright-report.json\"\n\
             exit {}\n",
        json_path.display(),
        exit_code
    );
    fs::write(&script_path, script).await?;
    let mut perms = fs::metadata(&script_path).await?.permissions();
    perms.set_mode(0o755);
    fs::set_permissions(&script_path, perms).await?;
    Ok(script_path)
}

#[tokio::test]
async fn run_returns_outcome_on_all_passing_report() -> TestResult {
    let scratch = TempDir::new()?;
    let canned = r#"{"suites":[{"title":"s","specs":[{"title":"t","tests":[{"results":[{"status":"passed"}]}]}],"suites":[]}]}"#;
    let stub = make_stub_npx(scratch.path(), canned, 0).await?;
    let runner = PlaywrightRunner::with_npx(stub);
    let outcome = runner
        .run(&sample_spec(), &workspace(scratch.path()))
        .await?;
    assert_eq!(outcome.verdict.passed, 1);
    assert_eq!(outcome.verdict.failed, 0);
    Ok(())
}

#[tokio::test]
async fn run_carries_captures_out_of_the_attachment() -> TestResult {
    let scratch = TempDir::new()?;
    let canned = include_str!("fixtures/playwright-captures.json");
    let stub = make_stub_npx(scratch.path(), canned, 0).await?;
    let runner = PlaywrightRunner::with_npx(stub);
    let outcome = runner
        .run(&sample_spec(), &workspace(scratch.path()))
        .await?;
    assert_eq!(
        outcome.captures.judge.get("6").map(String::as_str),
        Some("The reply mentions WebSocket and SSE.")
    );
    Ok(())
}

#[tokio::test]
async fn run_returns_failure_when_report_has_failed_test() -> TestResult {
    let scratch = TempDir::new()?;
    let canned = include_str!("fixtures/playwright-strict-mode.json");
    let stub = make_stub_npx(scratch.path(), canned, 1).await?;
    let runner = PlaywrightRunner::with_npx(stub);
    let res = runner.run(&sample_spec(), &workspace(scratch.path())).await;
    let Err(RunnerError::Report(ReportError::TestFailures {
        failed,
        total,
        failures,
        ..
    })) = res
    else {
        return Err(format!("expected TestFailures, got {res:?}").into());
    };
    if failed != 1 || total != 1 {
        return Err(format!("wrong counts: failed={failed} total={total}").into());
    }
    let Some(first) = failures.first() else {
        return Err("no failure detail captured".into());
    };
    if !first
        .message
        .contains("strict mode violation: resolved to 3 elements")
    {
        return Err(format!("locator text lost: {}", first.message).into());
    }
    Ok(())
}

#[tokio::test]
async fn invoke_error_when_no_report_and_nonzero_exit() -> TestResult {
    let scratch = TempDir::new()?;
    // Stub that exits non-zero and does NOT write any report.json.
    let script_path = scratch.path().join("fake-npx");
    let script = "#!/bin/sh\necho 'stdout detail' \necho 'simulated failure' >&2\nexit 17\n";
    fs::write(&script_path, script).await?;
    let mut perms = fs::metadata(&script_path).await?.permissions();
    perms.set_mode(0o755);
    fs::set_permissions(&script_path, perms).await?;

    let runner = PlaywrightRunner::with_npx(script_path);
    let res = runner.run(&sample_spec(), &workspace(scratch.path())).await;
    let Err(RunnerError::Playwright(PlaywrightError::Invoke {
        status,
        stdout_tail,
        stderr_tail,
    })) = res
    else {
        return Err(format!("expected Invoke, got {res:?}").into());
    };
    if status != Some(17) {
        return Err(format!("expected status 17, got {status:?}").into());
    }
    if !stderr_tail.contains("simulated failure") {
        return Err(format!("stderr_tail missing message: {stderr_tail}").into());
    }
    if !stdout_tail.contains("stdout detail") {
        return Err(format!("stdout_tail missing message: {stdout_tail}").into());
    }
    Ok(())
}

/// A tempdir workspace deleted the trace, video, and screenshot at the
/// exact moment they became useful. The workspace is a real directory now
/// and everything Playwright wrote into it is still there afterwards.
/// A stall before any test starts — here a stub `npx` that never exits —
/// is killed at the deadline and reported with what it printed.
#[tokio::test]
async fn an_invocation_past_its_budget_is_killed() -> TestResult {
    let scratch = TempDir::new()?;
    let script_path = scratch.path().join("hung-npx");
    fs::write(&script_path, "#!/bin/sh\necho resolving\nsleep 30\n").await?;
    let mut perms = fs::metadata(&script_path).await?.permissions();
    perms.set_mode(0o755);
    fs::set_permissions(&script_path, perms).await?;
    let runner = PlaywrightRunner::with_npx(script_path).with_launch_allowance(Duration::ZERO);
    // Long enough for a loaded machine to start `sh` and print before the
    // deadline, short enough that a kill that never comes fails the test.
    let spec = PlaywrightSpec {
        test_timeout: Duration::from_secs(3),
        ..sample_spec()
    };
    let started = Instant::now();
    let res = runner.run(&spec, &workspace(scratch.path())).await;
    if started.elapsed() >= Duration::from_secs(10) {
        return Err(format!("the deadline took {:?}", started.elapsed()).into());
    }
    match res {
        Err(RunnerError::Playwright(PlaywrightError::Timeout {
            stdout_tail,
            stderr_tail,
            ..
        })) => {
            assert!(
                stdout_tail.contains("resolving"),
                "stdout: {stdout_tail:?} stderr: {stderr_tail:?}"
            );
            Ok(())
        }
        other => Err(format!("expected Timeout, got {other:?}").into()),
    }
}

#[tokio::test]
async fn the_workspace_and_its_artifacts_survive_the_run() -> TestResult {
    let scratch = TempDir::new()?;
    let canned = r#"{"suites":[{"title":"s","specs":[{"title":"t","tests":[{"results":[{"status":"passed"}]}]}],"suites":[]}]}"#;
    let stub = make_stub_npx(scratch.path(), canned, 0).await?;
    let runner = PlaywrightRunner::with_npx(stub);
    let target = workspace(scratch.path());
    runner.run(&sample_spec(), &target).await?;

    for path in [
        target.spec_path(),
        target.config_path(),
        target.report_path(),
    ] {
        if !path.exists() {
            return Err(format!("{} did not survive the run", path.display()).into());
        }
    }
    Ok(())
}

/// A second run of the same scenario must not read as carrying the first
/// run's evidence, so the workspace is recreated empty each time.
#[tokio::test]
async fn a_rerun_clears_the_previous_run_artifacts() -> TestResult {
    let scratch = TempDir::new()?;
    let canned = r#"{"suites":[{"title":"s","specs":[{"title":"t","tests":[{"results":[{"status":"passed"}]}]}],"suites":[]}]}"#;
    let stub = make_stub_npx(scratch.path(), canned, 0).await?;
    let runner = PlaywrightRunner::with_npx(stub);
    let target = workspace(scratch.path());
    runner.run(&sample_spec(), &target).await?;

    let stale = target.dir.join("test-results").join("trace.zip");
    fs::create_dir_all(target.dir.join("test-results")).await?;
    fs::write(&stale, "stale").await?;
    runner.run(&sample_spec(), &target).await?;
    if stale.exists() {
        return Err("a previous run's artifact survived into the next run".into());
    }
    Ok(())
}

#[test]
fn from_path_returns_not_installed_when_npx_absent() -> TestResult {
    // An empty path string yields no candidate directories.
    let res = PlaywrightRunner::from_path(OsStr::new(""));
    if !matches!(
        res,
        Err(RunnerError::Playwright(PlaywrightError::NotInstalled))
    ) {
        return Err(format!("expected NotInstalled, got {:?}", res.err()).into());
    }
    // A path pointing at a directory with no `npx` also yields the error.
    let empty_dir = TempDir::new()?;
    let res2 = PlaywrightRunner::from_path(empty_dir.path().as_os_str());
    if !matches!(
        res2,
        Err(RunnerError::Playwright(PlaywrightError::NotInstalled))
    ) {
        return Err(format!("expected NotInstalled, got {:?}", res2.err()).into());
    }
    Ok(())
}

#[tokio::test]
async fn from_path_resolves_stub_npx_when_present() -> TestResult {
    let dir = TempDir::new()?;
    // Plant a stub binary named `npx`.
    let stub = make_stub_npx(dir.path(), "{}", 0).await?;
    let renamed = dir.path().join("npx");
    fs::rename(&stub, &renamed).await?;
    let runner = PlaywrightRunner::from_path(dir.path().as_os_str())?;
    assert_eq!(runner.npx, renamed);
    Ok(())
}
