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
// ABOUTME: Tests for the process registry — background spawns, spawns run to their exit, kill and
// ABOUTME: cleanup, captured variables, log assertions, and the group kill when a registry drops.

use std::error::Error as StdError;
use std::result::Result as StdResult;

use tempfile::tempdir;
use tokio::fs as tokio_fs;

use super::*;
use crate::parser::step_process_args::{LogPattern, VariableName};

type TestResult = StdResult<(), Box<dyn StdError>>;

fn spawn_args(id: &str, command: &str) -> SpawnArgs {
    SpawnArgs {
        id: id.to_owned(),
        from: None,
        command: Some(command.to_owned()),
        cwd: None,
        env: HashMap::new(),
        timeout_s: None,
        expect_exit: None,
        capture_stdout: None,
    }
}

fn kill_args(id: &str, grace_s: u32) -> KillArgs {
    KillArgs {
        id: id.to_owned(),
        grace_s,
        cleanup: None,
    }
}

fn process_error(err: RunnerError) -> StdResult<ProcessError, Box<dyn StdError>> {
    match err {
        RunnerError::Process(inner) => Ok(inner),
        other => Err(format!("expected a process error, got {other:?}").into()),
    }
}

#[tokio::test]
async fn kill_terminates_long_running_subprocess() -> TestResult {
    let mut reg = ProcessRegistry::default();
    reg.spawn(&spawn_args("sleeper", "/bin/sh -c 'sleep 30'"))
        .await?;
    let start = Instant::now();
    reg.kill_process(&kill_args("sleeper", 1)).await?;
    let elapsed = start.elapsed();
    if elapsed >= Duration::from_secs(5) {
        return Err(format!("kill took {elapsed:?} — should be about two graces").into());
    }
    Ok(())
}

#[tokio::test]
async fn duplicate_id_rejected() -> TestResult {
    let mut reg = ProcessRegistry::default();
    reg.spawn(&spawn_args("dup", "/bin/sh -c 'sleep 5'"))
        .await?;
    let again = reg.spawn(&spawn_args("dup", "/bin/sh -c 'sleep 5'")).await;
    let Err(err) = again else {
        return Err("expected DuplicateProcessId".into());
    };
    let ProcessError::DuplicateProcessId { id } = process_error(err)? else {
        return Err("expected DuplicateProcessId".into());
    };
    assert_eq!(id, "dup");
    reg.kill_process(&kill_args("dup", 1)).await?;
    Ok(())
}

#[tokio::test]
async fn unknown_kill_id_errors() -> TestResult {
    let mut reg = ProcessRegistry::default();
    let Err(err) = reg.kill_process(&kill_args("ghost", 1)).await else {
        return Err("expected UnknownProcess".into());
    };
    let ProcessError::UnknownProcess { id } = process_error(err)? else {
        return Err("expected UnknownProcess".into());
    };
    assert_eq!(id, "ghost");
    Ok(())
}

#[tokio::test]
async fn missing_command_returns_spawn_missing_source() -> TestResult {
    let mut reg = ProcessRegistry::default();
    let mut args = spawn_args("from-only", "unused");
    args.from = Some("SAMPLE.md".to_owned());
    args.command = None;
    let Err(err) = reg.spawn(&args).await else {
        return Err("expected SpawnMissingSource".into());
    };
    if !matches!(process_error(err)?, ProcessError::SpawnMissingSource { .. }) {
        return Err("expected SpawnMissingSource".into());
    }
    Ok(())
}

#[tokio::test]
async fn spawn_writes_command_stdout_to_log() -> TestResult {
    let mut reg = ProcessRegistry::default();
    reg.spawn(&spawn_args("echo-once", "/bin/sh -c 'echo hello-mirroir'"))
        .await?;
    reg.assert_log(&AssertLogArgs {
        id: "echo-once".to_owned(),
        pattern: "hello-mirroir".to_owned(),
        flags: None,
        timeout_s: Some(2),
    })
    .await?;
    reg.kill_process(&kill_args("echo-once", 1)).await?;
    Ok(())
}

#[tokio::test]
async fn assert_log_clean_passes_when_allow_exempts_deny() -> TestResult {
    let mut reg = ProcessRegistry::default();
    reg.spawn(&spawn_args(
        "rate-limited",
        "/bin/sh -c 'echo \"Disabled retry on ERROR.RATE_LIMIT\"; echo ok'",
    ))
    .await?;
    reg.kill_process(&kill_args("rate-limited", 1)).await?;
    reg.assert_log_clean(&AssertLogCleanArgs {
        id: "rate-limited".to_owned(),
        deny: vec![LogPattern {
            pattern: r"\bERROR\b".to_owned(),
            flags: None,
        }],
        allow: vec![LogPattern {
            pattern: "Disabled retry on ERROR\\.RATE_LIMIT".to_owned(),
            flags: None,
        }],
    })
    .await?;
    Ok(())
}

#[tokio::test]
async fn assert_log_clean_fails_on_bare_error() -> TestResult {
    let mut reg = ProcessRegistry::default();
    reg.spawn(&spawn_args(
        "noisy",
        "/bin/sh -c 'echo \"ERROR something exploded\"'",
    ))
    .await?;
    reg.kill_process(&kill_args("noisy", 1)).await?;
    let res = reg
        .assert_log_clean(&AssertLogCleanArgs {
            id: "noisy".to_owned(),
            deny: vec![LogPattern {
                pattern: r"\bERROR\b".to_owned(),
                flags: None,
            }],
            allow: vec![],
        })
        .await;
    let Err(err) = res else {
        return Err("expected LogAssertion".into());
    };
    if !matches!(process_error(err)?, ProcessError::LogAssertion { .. }) {
        return Err("expected LogAssertion".into());
    }
    Ok(())
}

/// Regression for the `--run-scenario` smoke path: spawn → kill → `assert_log`
/// with no explicit sleep, mirroring how scenario YAML is authored.
#[tokio::test]
async fn assert_log_after_kill_sees_full_captured_output() -> TestResult {
    let mut reg = ProcessRegistry::default();
    reg.spawn(&spawn_args(
        "fast-echo",
        "/bin/sh -c 'echo hello-from-mirroir-run'",
    ))
    .await?;
    reg.kill_process(&kill_args("fast-echo", 2)).await?;
    reg.assert_log(&AssertLogArgs {
        id: "fast-echo".to_owned(),
        pattern: "hello-from-mirroir-run".to_owned(),
        flags: None,
        timeout_s: Some(2),
    })
    .await?;
    Ok(())
}

/// One byte that is not UTF-8 must not blind every later assertion.
#[tokio::test]
async fn assert_log_reads_a_log_with_invalid_utf8() -> TestResult {
    let mut reg = ProcessRegistry::default();
    reg.spawn(&spawn_args(
        "binary",
        "/bin/sh -c 'printf \"\\377 then ready\\n\"'",
    ))
    .await?;
    reg.kill_process(&kill_args("binary", 1)).await?;
    reg.assert_log(&AssertLogArgs {
        id: "binary".to_owned(),
        pattern: "then ready".to_owned(),
        flags: None,
        timeout_s: Some(1),
    })
    .await?;
    Ok(())
}

#[tokio::test]
async fn capture_stdout_binds_the_trimmed_output() -> TestResult {
    let mut reg = ProcessRegistry::default();
    let mut args = spawn_args("tmpdir", "/bin/sh -c 'echo /tmp/somewhere'");
    args.capture_stdout = Some(VariableName::try_from("tmpdir_path".to_owned())?);
    reg.spawn(&args).await?;
    assert_eq!(
        reg.variables().get("tmpdir_path").map(String::as_str),
        Some("/tmp/somewhere")
    );
    if reg.is_live("tmpdir") {
        return Err("a spawn run to its exit must not stay live".into());
    }
    Ok(())
}

#[tokio::test]
async fn an_exit_code_other_than_expect_exit_fails_the_step() -> TestResult {
    let mut reg = ProcessRegistry::default();
    let mut args = spawn_args("cli", "/bin/sh -c 'exit 3'");
    args.expect_exit = Some(0);
    let Err(err) = reg.spawn(&args).await else {
        return Err("exit 3 against expect_exit 0 must fail".into());
    };
    let ProcessError::UnexpectedExit {
        expected, actual, ..
    } = process_error(err)?
    else {
        return Err("expected UnexpectedExit".into());
    };
    assert_eq!(expected, 0);
    assert_eq!(actual, "exit code 3");

    args.expect_exit = Some(3);
    args.id = "cli-3".to_owned();
    reg.spawn(&args).await?;
    Ok(())
}

#[tokio::test]
async fn a_spawn_past_its_timeout_is_killed_and_fails() -> TestResult {
    let mut reg = ProcessRegistry::default();
    let mut args = spawn_args("slow", "/bin/sh -c 'sleep 30'");
    args.timeout_s = Some(1);
    let start = Instant::now();
    let Err(err) = reg.spawn(&args).await else {
        return Err("a 30 s sleep under a 1 s timeout must fail".into());
    };
    if start.elapsed() >= Duration::from_secs(5) {
        return Err(format!("the timeout took {:?}", start.elapsed()).into());
    }
    if !matches!(
        process_error(err)?,
        ProcessError::Timeout { timeout_s: 1, .. }
    ) {
        return Err("expected Timeout".into());
    }
    Ok(())
}

/// The spec's `cli` archetype: capture a temp dir, then remove it with the
/// captured path in a `kill:` cleanup on the already-exited process.
#[tokio::test]
async fn cleanup_runs_after_the_process_has_exited() -> TestResult {
    let scratch = tempdir()?;
    let dir = scratch.path().join("made");
    let mut reg = ProcessRegistry::default();
    let mut args = spawn_args(
        "tmpdir",
        &format!("/bin/sh -c 'mkdir {0} && echo {0}'", dir.display()),
    );
    args.capture_stdout = Some(VariableName::try_from("tmpdir_path".to_owned())?);
    reg.spawn(&args).await?;
    if !tokio_fs::try_exists(&dir).await? {
        return Err("the spawn did not create the directory".into());
    }
    let kill = KillArgs {
        cleanup: Some("rm -rf ${tmpdir_path}".to_owned()),
        ..kill_args("tmpdir", 1)
    }
    .with_captures(reg.variables());
    reg.kill_process(&kill).await?;
    if tokio_fs::try_exists(&dir).await? {
        return Err("cleanup did not run".into());
    }
    Ok(())
}

#[tokio::test]
async fn a_failing_cleanup_fails_the_kill() -> TestResult {
    let mut reg = ProcessRegistry::default();
    reg.spawn(&spawn_args("short", "/bin/sh -c 'true'")).await?;
    let kill = KillArgs {
        cleanup: Some("/bin/sh -c 'exit 7'".to_owned()),
        ..kill_args("short", 1)
    };
    let Err(err) = reg.kill_process(&kill).await else {
        return Err("a cleanup exiting 7 must fail the step".into());
    };
    let ProcessError::CleanupFailed { actual, .. } = process_error(err)? else {
        return Err("expected CleanupFailed".into());
    };
    assert_eq!(actual, "exit code 7");
    Ok(())
}

/// A spawn run to its exit may repeat an id whose process is gone; a live id
/// is still refused.
#[tokio::test]
async fn a_spawn_run_to_its_exit_may_reuse_an_exited_id() -> TestResult {
    let mut reg = ProcessRegistry::default();
    let mut args = spawn_args("cli", "/bin/sh -c 'true'");
    args.expect_exit = Some(0);
    reg.spawn(&args).await?;
    reg.spawn(&args).await?;
    Ok(())
}

/// Scenarios sharing one session registry each spawn and kill the same helper
/// id: the second spawn reuses the killed id.
#[tokio::test]
async fn a_background_spawn_may_reuse_a_killed_id() -> TestResult {
    let mut reg = ProcessRegistry::default();
    let args = spawn_args("helper", "/bin/sh -c 'sleep 30'");
    reg.spawn(&args).await?;
    reg.kill_process(&kill_args("helper", 1)).await?;
    reg.spawn(&args).await?;
    if !reg.is_live("helper") {
        return Err("the second spawn did not start".into());
    }
    reg.kill_process(&kill_args("helper", 1)).await?;
    Ok(())
}

/// A command that leaves a background helper holding stdout still binds what
/// it printed, promptly: the helper goes with the leader's group.
#[tokio::test]
async fn capture_stdout_is_not_held_by_a_background_helper() -> TestResult {
    let mut reg = ProcessRegistry::default();
    let mut args = spawn_args("forks", "/bin/sh -c 'sleep 30 & echo hi'");
    args.capture_stdout = Some(VariableName::try_from("greeting".to_owned())?);
    let start = Instant::now();
    reg.spawn(&args).await?;
    if start.elapsed() >= LOG_PUMP_JOIN_TIMEOUT {
        return Err(format!("the capture waited {:?} on the helper", start.elapsed()).into());
    }
    assert_eq!(
        reg.variables().get("greeting").map(String::as_str),
        Some("hi")
    );
    Ok(())
}

/// A registry dropped before its `kill:` — an error path, or the run future
/// dropped on Ctrl-C — takes the whole process tree with it.
#[tokio::test]
async fn dropping_the_registry_kills_every_group() -> TestResult {
    let scratch = tempdir()?;
    let marker = scratch.path().join("survived");
    let mut reg = ProcessRegistry::default();
    reg.spawn(&spawn_args(
        "tree",
        &format!(
            "/bin/sh -c '(sleep 1 && touch {}) & wait'",
            marker.display()
        ),
    ))
    .await?;
    sleep(Duration::from_millis(100)).await;
    drop(reg);
    sleep(Duration::from_millis(1500)).await;
    if tokio_fs::try_exists(&marker).await? {
        return Err("a forked grandchild outlived the dropped registry".into());
    }
    Ok(())
}
