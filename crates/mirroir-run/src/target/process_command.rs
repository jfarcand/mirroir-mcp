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
// ABOUTME: Command-line plumbing of the process target: tokenizing a `command:` / `cleanup:`,
// ABOUTME: running a `kill:` step's cleanup to completion, and naming how a process ended.

#[cfg(unix)]
use std::os::unix::process::ExitStatusExt as _;
use std::process::{ExitStatus, Stdio};
use std::time::Duration;

use tokio::process::Command;
use tokio::time::timeout;
use tracing::{info, warn};

use crate::error::Result;
use crate::subprocess::GroupChild;
use crate::target::process_error::ProcessError;

/// How long a `kill:` step's `cleanup:` command may run before it is killed
/// and the step fails. Cleanup is housekeeping (`rm -rf` a temp dir), so a
/// minute is generous; one that hangs must not hang the run.
const CLEANUP_TIMEOUT: Duration = Duration::from_secs(60);

/// Split `command_line` into a program and its arguments with shell-words —
/// quoting is honoured, but no shell runs, so signals reach the real process.
///
/// # Errors
///
/// * [`ProcessError::CommandLine`] when the line does not tokenize.
/// * [`ProcessError::EmptyCommand`] when it holds no program.
pub fn command_for(id: &str, command_line: &str) -> Result<Command> {
    let parts = shell_words::split(command_line).map_err(|source| ProcessError::CommandLine {
        id: id.to_owned(),
        command: command_line.to_owned(),
        source,
    })?;
    let Some((program, args)) = parts.split_first() else {
        return Err(ProcessError::EmptyCommand { id: id.to_owned() }.into());
    };
    let mut cmd = Command::new(program);
    cmd.args(args);
    Ok(cmd)
}

/// Run a `kill:` step's `cleanup:` command to completion.
///
/// # Errors
///
/// * Anything [`command_for`] returns.
/// * [`ProcessError::Spawn`] when the command cannot start.
/// * [`ProcessError::Control`] when waiting on it fails.
/// * [`ProcessError::CleanupFailed`] when it exits non-zero, is killed by a
///   signal, or outlives [`CLEANUP_TIMEOUT`].
pub async fn run_cleanup(id: &str, command_line: &str) -> Result<()> {
    let mut cmd = command_for(id, command_line)?;
    cmd.stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    let mut child = GroupChild::spawn(id, &mut cmd).map_err(|source| ProcessError::Spawn {
        id: id.to_owned(),
        command: command_line.to_owned(),
        source,
    })?;
    let Ok(waited) = timeout(CLEANUP_TIMEOUT, child.wait()).await else {
        if let Err(error) = child.kill().await {
            warn!(id, %error, "cleanup did not die on SIGKILL");
        }
        return Err(ProcessError::CleanupFailed {
            id: id.to_owned(),
            command: command_line.to_owned(),
            actual: format!("no exit within {}s", CLEANUP_TIMEOUT.as_secs()),
        }
        .into());
    };
    let status = waited.map_err(|source| ProcessError::Control {
        id: id.to_owned(),
        context: "wait for the cleanup command",
        source,
    })?;
    if !status.success() {
        return Err(ProcessError::CleanupFailed {
            id: id.to_owned(),
            command: command_line.to_owned(),
            actual: describe_exit(status),
        }
        .into());
    }
    info!(id, command = command_line, "cleanup finished");
    Ok(())
}

/// How a process ended, as a reader would say it: `exit code 3`, or the
/// signal that killed it.
#[must_use]
pub fn describe_exit(status: ExitStatus) -> String {
    if let Some(code) = status.code() {
        return format!("exit code {code}");
    }
    #[cfg(unix)]
    if let Some(signal) = status.signal() {
        return format!("signal {signal}");
    }
    "an unknown status".to_owned()
}
