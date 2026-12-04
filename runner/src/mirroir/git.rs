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
// ABOUTME: The git invocations the `.mirroir/` pipeline makes — clone, HEAD lookup, and checkout provenance.
// ABOUTME: Shared by lockfile generation (provenance) and `pack install` (fetch + commit identity).

use std::io::{self, Read};
#[cfg(unix)]
use std::os::unix::process::CommandExt as _;
use std::path::Path;
use std::process::{Child, Command, ExitStatus, Stdio};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

#[cfg(unix)]
use nix::sys::signal::{Signal, kill};
#[cfg(unix)]
use nix::unistd::Pid;
use tracing::warn;

use crate::error::Result;
use crate::mirroir::error::MirroirError;
use crate::parser::lockfile::GitSource;
use crate::target::process_command::describe_exit;

/// The entry that marks a directory as the root of a git checkout.
const GIT_DIR: &str = ".git";

/// How long one git command may run. A `pack install` clone is the long one;
/// a network that stalls it must fail the command, not hang the run.
const GIT_TIMEOUT: Duration = Duration::from_secs(600);

/// How often a running git command is checked for its exit.
const GIT_POLL_INTERVAL: Duration = Duration::from_millis(20);

/// The `HEAD` commit of the checkout rooted at `dir`, or `None` when `dir`
/// is not itself a checkout root.
///
/// A directory nested inside some other repository — a hand-copied pack under
/// a `$HOME` kept in git — answers `git rev-parse` with that repository's
/// commit, so the root is checked before git is asked.
#[must_use]
pub fn checkout_head(dir: &Path) -> Option<String> {
    if !dir.join(GIT_DIR).exists() {
        return None;
    }
    run_git(dir, &["rev-parse", "HEAD"]).ok()
}

/// The provenance of the git checkout rooted at `dir`: its `origin` URL, its
/// `HEAD` commit, and the tag `HEAD` sits exactly on, when there is one.
///
/// # Errors
///
/// * [`MirroirError::NotACheckout`] when `dir` is not a checkout root.
/// * Anything [`run_git`] returns, e.g. for a checkout with no `origin`.
pub fn gather_git_source(dir: &Path) -> Result<GitSource> {
    if !dir.join(GIT_DIR).exists() {
        return Err(MirroirError::NotACheckout {
            dir: dir.to_path_buf(),
        }
        .into());
    }
    let url = run_git(dir, &["remote", "get-url", "origin"])?;
    let commit = run_git(dir, &["rev-parse", "HEAD"])?;
    let tag = run_git(dir, &["describe", "--tags", "--exact-match", "HEAD"]).ok();
    Ok(GitSource { url, tag, commit })
}

/// Run `git <args>` in `dir` and return its trimmed standard output.
///
/// Git leads its own process group and gets [`GIT_TIMEOUT`]: past it the
/// group — git and the transport helpers it forked — is killed.
///
/// # Errors
///
/// * [`MirroirError::GitSpawn`] when git cannot be started.
/// * [`MirroirError::GitFailed`] when it exits non-zero, is killed by a
///   signal, or misses its deadline; it carries git's stderr.
pub fn run_git(dir: &Path, args: &[&str]) -> Result<String> {
    run_git_within(dir, args, GIT_TIMEOUT)
}

fn run_git_within(dir: &Path, args: &[&str], deadline: Duration) -> Result<String> {
    let failure = |outcome: String, stderr: &[u8]| MirroirError::GitFailed {
        args: args.join(" "),
        cwd: dir.to_path_buf(),
        outcome,
        stderr: String::from_utf8_lossy(stderr).trim().to_owned(),
    };
    let mut cmd = Command::new("git");
    cmd.args(args)
        .current_dir(dir)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    #[cfg(unix)]
    cmd.process_group(0);
    let mut child = cmd.spawn().map_err(|source| MirroirError::GitSpawn {
        args: args.join(" "),
        cwd: dir.to_path_buf(),
        source,
    })?;
    let stdout = read_to_end(child.stdout.take());
    let stderr = read_to_end(child.stderr.take());
    let waited = wait_until(&mut child, Instant::now() + deadline);
    let status = match waited {
        Ok(Some(status)) => status,
        Ok(None) => {
            kill_group(&mut child);
            return Err(failure(format!("no exit within {deadline:?}"), &joined(stderr)).into());
        }
        Err(error) => {
            kill_group(&mut child);
            return Err(failure(format!("a failed wait ({error})"), &joined(stderr)).into());
        }
    };
    let stderr = joined(stderr);
    if !status.success() {
        return Err(failure(describe_exit(status), &stderr).into());
    }
    Ok(String::from_utf8_lossy(&joined(stdout)).trim().to_owned())
}

/// Poll `child` until it exits or `deadline` passes (`Ok(None)`).
fn wait_until(child: &mut Child, deadline: Instant) -> io::Result<Option<ExitStatus>> {
    loop {
        if let Some(status) = child.try_wait()? {
            return Ok(Some(status));
        }
        if Instant::now() >= deadline {
            return Ok(None);
        }
        thread::sleep(GIT_POLL_INTERVAL);
    }
}

/// SIGKILL the process group `child` leads, then the child itself, and reap it.
fn kill_group(child: &mut Child) {
    #[cfg(unix)]
    if let Ok(pid) = i32::try_from(child.id()) {
        // A negative pid targets the process group whose id is the child's pid.
        if let Err(error) = kill(Pid::from_raw(-pid), Signal::SIGKILL) {
            warn!(%error, "SIGKILL to the git process group failed");
        }
    }
    if let Err(error) = child.kill().and_then(|()| child.wait().map(drop)) {
        warn!(%error, "git did not die on SIGKILL");
    }
}

/// Read `stream` to its end on a thread of its own, so a child that writes
/// more than a pipe holds never blocks waiting for a reader.
fn read_to_end<R: Read + Send + 'static>(stream: Option<R>) -> JoinHandle<Vec<u8>> {
    thread::spawn(move || {
        let mut buf = Vec::new();
        if let Some(mut stream) = stream
            && let Err(error) = stream.read_to_end(&mut buf)
        {
            warn!(%error, "reading git output failed");
        }
        buf
    })
}

/// What a [`read_to_end`] thread read; empty, with a warning, if it panicked.
fn joined(reader: JoinHandle<Vec<u8>>) -> Vec<u8> {
    reader.join().unwrap_or_else(|_| {
        warn!("a git output reader panicked");
        Vec::new()
    })
}

#[cfg(test)]
mod tests {
    use std::error::Error as StdError;
    use std::result::Result as StdResult;

    use tempfile::TempDir;

    use super::*;
    use crate::error::RunnerError;

    type TestResult = StdResult<(), Box<dyn StdError>>;

    /// A git command that outlives its deadline is killed with what it forked
    /// — here the shell and `sleep` an alias runs — and reported promptly.
    #[test]
    fn a_git_command_past_its_deadline_is_killed() -> TestResult {
        let dir = TempDir::new()?;
        let started = Instant::now();
        let res = run_git_within(
            dir.path(),
            &["-c", "alias.nap=!sleep 30", "nap"],
            Duration::from_millis(500),
        );
        if started.elapsed() >= Duration::from_secs(10) {
            return Err(format!("the deadline took {:?}", started.elapsed()).into());
        }
        match res {
            Err(RunnerError::Mirroir(MirroirError::GitFailed { outcome, .. }))
                if outcome.starts_with("no exit within") =>
            {
                Ok(())
            }
            other => Err(format!("expected a missed deadline, got {other:?}").into()),
        }
    }
}
