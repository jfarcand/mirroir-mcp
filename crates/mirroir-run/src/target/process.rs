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
// ABOUTME: Process target — spawn (in the background or to its exit), kill, wait_port, assert_log{,_clean}.
// ABOUTME: Each subprocess leads its own process group, logged to a temp file, killed with its group on drop.

use std::collections::HashMap;
use std::fs as stdfs;
use std::io;
use std::path::PathBuf;
use std::process::Stdio;
use std::time::Duration;

use tempfile::TempDir;
use tokio::fs;
use tokio::task::JoinHandle;
use tokio::time::{Instant, sleep, timeout};
use tracing::{debug, info, warn};

use crate::error::{Result, RunnerError};
use crate::parser::step::{AssertLogArgs, AssertLogCleanArgs, KillArgs, SpawnArgs, WaitPortArgs};
use crate::subprocess::GroupChild;
use crate::target::process_command::{command_for, describe_exit, run_cleanup};
use crate::target::process_error::ProcessError;
use crate::target::process_log::{StdoutCapture, build_regex, pump_streams};
use crate::target::process_port::wait_for_port;

/// Default poll deadline for `assert_log:` when the YAML omits `timeout_s`.
const ASSERT_LOG_DEFAULT_TIMEOUT_S: u32 = 5;

/// How long a spawn that runs to its exit may take when it names no
/// `timeout_s:` — an `expect_exit:` or `capture_stdout:` alone.
const RUN_TO_EXIT_DEFAULT_TIMEOUT_S: u32 = 300;

/// How long a stopped process's log pump may take to drain. Only a process
/// that escaped its group (a daemon that called `setsid`) can still hold the
/// pipe past its parent's death; the log keeps what arrived before it.
const LOG_PUMP_JOIN_TIMEOUT: Duration = Duration::from_secs(5);

/// The log pump: copies the child's output into its log and returns what its
/// stdout carried when the spawn captures it.
type LogPump = JoinHandle<io::Result<Vec<u8>>>;

/// Runtime state for one subprocess that was started by a `spawn:` step.
struct ProcessHandle {
    /// The live process; `None` once it has exited or been killed.
    child: Option<GroupChild>,
    log_path: PathBuf,
    /// Owned tempdir — dropped (and unlinked) when the handle is dropped.
    _log_dir: TempDir,
    log_pump: Option<LogPump>,
}

/// In-memory registry of subprocesses managed by the runner.
///
/// Step dispatchers call [`Self::spawn`] / [`Self::kill_process`] /
/// [`Self::wait_port`] / [`Self::assert_log`] / [`Self::assert_log_clean`]
/// in scenario order. A registry instance is scoped to a scenario run or a
/// sample session: every process it holds leads its own process group, and
/// dropping the registry — an error path, or the run future dropped on
/// Ctrl-C — SIGKILLs each group still alive (see [`GroupChild`]).
///
/// It also holds the variables `spawn: { capture_stdout: … }` steps bound,
/// which the steps after them expand.
#[derive(Default)]
pub struct ProcessRegistry {
    processes: HashMap<String, ProcessHandle>,
    variables: HashMap<String, String>,
}

impl ProcessRegistry {
    /// Implements the `spawn:` step. Tokenizes `args.command` with
    /// shell-words (no shell layer, signals reach the real child) and
    /// captures stdout + stderr to a temp log file.
    ///
    /// A plain spawn leaves the process running in the background. A spawn
    /// that names `timeout_s`, `expect_exit` or `capture_stdout` runs it to
    /// its exit within the step: past `timeout_s` (default
    /// [`RUN_TO_EXIT_DEFAULT_TIMEOUT_S`]) its group is killed and the step
    /// fails; an exit code other than `expect_exit` (default 0) fails the
    /// step; and `capture_stdout` binds what it printed. Any spawn may reuse
    /// the id of a process that has exited or been killed — a new handle and
    /// log replace the old one — so scenarios sharing a session registry can
    /// each spawn and kill the same helper.
    ///
    /// # Errors
    ///
    /// * [`ProcessError::DuplicateProcessId`] when the id is already live.
    /// * [`ProcessError::SpawnMissingSource`] when neither `command` nor `from` is provided.
    /// * [`ProcessError::CommandLine`] / [`ProcessError::EmptyCommand`] for a
    ///   command line that does not tokenize into a program.
    /// * [`ProcessError::Spawn`] when the process cannot start.
    /// * [`RunnerError::Io`] when the temp log directory cannot be created.
    /// * [`ProcessError::Timeout`], [`ProcessError::UnexpectedExit`] and
    ///   [`ProcessError::LogPump`] for a spawn run to its exit.
    pub async fn spawn(&mut self, args: &SpawnArgs) -> Result<()> {
        if self.is_live(&args.id) {
            return Err(ProcessError::DuplicateProcessId {
                id: args.id.clone(),
            }
            .into());
        }
        self.start(args)?;
        if args.runs_to_exit() {
            self.run_to_exit(args).await?;
        }
        Ok(())
    }

    /// Variant of [`Self::spawn`] for `boot_once: true` sample runs: when the
    /// id is already live — the session boot — returns `Ok(())` and logs
    /// instead of erroring, so a scenario's `spawn: { from: SAMPLE.md }`
    /// stays portable between per-scenario and session-scoped runs.
    ///
    /// # Errors
    ///
    /// Same as [`Self::spawn`] except [`ProcessError::DuplicateProcessId`] is
    /// never returned for a live process.
    pub async fn ensure_spawned(&mut self, args: &SpawnArgs) -> Result<()> {
        if self.is_live(&args.id) {
            info!(id = %args.id, "ensure_spawned: id already live; skipping re-spawn");
            return Ok(());
        }
        self.spawn(args).await
    }

    /// Whether `id` names a process that is still running.
    #[must_use]
    pub fn is_live(&self, id: &str) -> bool {
        self.processes
            .get(id)
            .is_some_and(|handle| handle.child.is_some())
    }

    /// The variables `capture_stdout:` steps have bound so far.
    #[must_use]
    pub const fn variables(&self) -> &HashMap<String, String> {
        &self.variables
    }

    fn start(&mut self, args: &SpawnArgs) -> Result<()> {
        let Some(command_line) = args.command.as_deref() else {
            return Err(ProcessError::SpawnMissingSource {
                id: args.id.clone(),
            }
            .into());
        };
        let mut cmd = command_for(&args.id, command_line)?;

        let log_dir = TempDir::new().map_err(|source| RunnerError::Io {
            context: format!("create tempdir for spawn `{}`", args.id),
            source,
        })?;
        let log_path = log_dir.path().join(format!("{}.log", args.id));
        // Pre-create the log file synchronously so subsequent `assert_log:`
        // steps never race against the async pump task creating it.
        stdfs::File::create(&log_path).map_err(|source| RunnerError::Io {
            context: format!("pre-create log file for spawn `{}`", args.id),
            source,
        })?;

        if let Some(cwd) = &args.cwd {
            cmd.current_dir(cwd);
        }
        cmd.envs(&args.env)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        let mut child =
            GroupChild::spawn(&args.id, &mut cmd).map_err(|source| ProcessError::Spawn {
                id: args.id.clone(),
                command: command_line.to_owned(),
                source,
            })?;
        let streams = (
            child.child_mut().stdout.take(),
            child.child_mut().stderr.take(),
        );
        let (Some(stdout), Some(stderr)) = streams else {
            return Err(ProcessError::Control {
                id: args.id.clone(),
                context: "take the piped stdout and stderr",
                source: io::Error::from(io::ErrorKind::BrokenPipe),
            }
            .into());
        };
        let capture = if args.capture_stdout.is_some() {
            StdoutCapture::Keep
        } else {
            StdoutCapture::Discard
        };
        let log_pump = tokio::spawn(pump_streams(stdout, stderr, log_path.clone(), capture));

        info!(
            id = %args.id,
            command = %command_line,
            log = %log_path.display(),
            "spawned subprocess"
        );
        self.processes.insert(
            args.id.clone(),
            ProcessHandle {
                child: Some(child),
                log_path,
                _log_dir: log_dir,
                log_pump: Some(log_pump),
            },
        );
        Ok(())
    }

    /// Wait for a just-started spawn to exit, then check its exit code and
    /// bind its captured stdout.
    async fn run_to_exit(&mut self, args: &SpawnArgs) -> Result<()> {
        let handle = self.handle_mut(&args.id)?;
        let Some(mut child) = handle.child.take() else {
            return Ok(());
        };
        let timeout_s = args.timeout_s.unwrap_or(RUN_TO_EXIT_DEFAULT_TIMEOUT_S);
        let ceiling = Duration::from_secs(u64::from(timeout_s));
        let Ok(waited) = timeout(ceiling, child.wait()).await else {
            child.kill().await.map_err(|source| ProcessError::Control {
                id: args.id.clone(),
                context: "kill a spawn past its timeout",
                source,
            })?;
            join_pump(&args.id, handle.log_pump.take()).await?;
            return Err(ProcessError::Timeout {
                id: args.id.clone(),
                timeout_s,
            }
            .into());
        };
        let status = waited.map_err(|source| ProcessError::Control {
            id: args.id.clone(),
            context: "wait for a spawn to exit",
            source,
        })?;
        // The group may hold a forked helper still writing the pipe; dropping
        // the handle SIGKILLs the group, which closes it.
        drop(child);
        let stdout = join_pump(&args.id, handle.log_pump.take()).await?;
        let expected = args.expect_exit.unwrap_or(0);
        if status.code() != Some(expected) {
            return Err(ProcessError::UnexpectedExit {
                id: args.id.clone(),
                expected,
                actual: describe_exit(status),
            }
            .into());
        }
        info!(id = %args.id, status = %describe_exit(status), "subprocess ran to its exit");
        if let Some(name) = &args.capture_stdout {
            let text = String::from_utf8_lossy(&stdout);
            let value = text.trim_end_matches(['\n', '\r']).to_owned();
            debug!(id = %args.id, variable = %name, "bound captured stdout");
            self.variables.insert(name.as_str().to_owned(), value);
        }
        Ok(())
    }

    /// Implements the `kill:` step: waits up to `grace_s` for the process to
    /// exit on its own, then SIGTERMs its process group and waits up to
    /// `grace_s` again, then SIGKILLs the group and the process — so a step
    /// can take up to twice `grace_s`. The log pump is joined so later
    /// [`Self::assert_log`] calls see the final output, and the step's
    /// `cleanup:` command, if any, runs once the process is gone — also when
    /// it had already exited (a spawn run to its exit, or an earlier `kill:`).
    ///
    /// The handle stays in the registry with `child = None` afterwards, so
    /// post-mortem `assert_log:` steps can still read the captured log.
    ///
    /// # Errors
    ///
    /// * [`ProcessError::UnknownProcess`] when no spawn matches the id.
    /// * [`ProcessError::Control`] when killing or reaping the process fails.
    /// * [`ProcessError::LogPump`] when copying its output into the log failed.
    /// * Anything [`run_cleanup`] returns.
    pub async fn kill_process(&mut self, args: &KillArgs) -> Result<()> {
        self.stop(&args.id, args.grace_s).await?;
        if let Some(cleanup) = &args.cleanup {
            run_cleanup(&args.id, cleanup).await?;
        }
        Ok(())
    }

    async fn stop(&mut self, id: &str, grace_s: u32) -> Result<()> {
        let handle = self.handle_mut(id)?;
        let Some(mut child) = handle.child.take() else {
            info!(id, "kill: child already terminated; skipping");
            return Ok(());
        };
        let grace = Duration::from_secs(u64::from(grace_s));
        // Waiting for a natural exit first keeps a fast subprocess from losing
        // output it has not flushed yet — `/bin/sh -c 'echo X'` typically
        // loses it if SIGTERMed before exec'ing `echo`.
        let natural = matches!(timeout(grace, child.wait()).await, Ok(Ok(_)));
        let graceful = if natural {
            true
        } else {
            child.terminate();
            let exited = matches!(timeout(grace, child.wait()).await, Ok(Ok(_)));
            if !exited {
                debug!(id, "SIGTERM grace expired, sending SIGKILL");
                child.kill().await.map_err(|source| ProcessError::Control {
                    id: id.to_owned(),
                    context: "SIGKILL after the SIGTERM grace",
                    source,
                })?;
            }
            exited
        };
        // Whatever the group still holds goes with it, and with them every
        // holder of the log pipe.
        drop(child);
        join_pump(id, handle.log_pump.take()).await?;
        info!(id, graceful, "subprocess terminated");
        Ok(())
    }

    /// Implements the `wait_port:` step. Polls both the IPv4 (`127.0.0.1`) and
    /// IPv6 (`[::1]`) loopback addresses for `<port>` at 100ms intervals up to
    /// `args.timeout_s`. Checking both matters because dev servers differ in
    /// which loopback they bind — Vite, for example, binds `[::1]` only when
    /// told to listen on `localhost`, so an IPv4-only probe would never see it.
    /// `expect: open` passes once either address connects; `expect: closed`
    /// passes once both refuse.
    ///
    /// # Errors
    ///
    /// [`ProcessError::WaitPortTimeout`] when the expected state is not
    /// observed before the deadline.
    pub async fn wait_port(&self, args: &WaitPortArgs) -> Result<()> {
        wait_for_port(args).await
    }

    /// Implements the `assert_log:` step.
    ///
    /// Polls the captured log every ~100ms until the pattern matches or
    /// `args.timeout_s` (defaulting to 5 s) elapses. This mirrors
    /// Playwright's "expect-with-retry" model so authors don't have to
    /// manually sync `assert_log` with a `kill:` step.
    ///
    /// # Errors
    ///
    /// * [`ProcessError::UnknownProcess`] when the id is not registered.
    /// * [`RunnerError::Io`] when the log file cannot be read.
    /// * [`ProcessError::RegexFlags`] on unsupported flag characters.
    /// * [`RunnerError::RegexCompile`] when the pattern is invalid.
    /// * [`ProcessError::LogAssertion`] when no line matches before the deadline.
    pub async fn assert_log(&self, args: &AssertLogArgs) -> Result<()> {
        let re = build_regex(&args.pattern, args.flags.as_deref())?;
        let timeout_s = args.timeout_s.unwrap_or(ASSERT_LOG_DEFAULT_TIMEOUT_S);
        let deadline = Instant::now() + Duration::from_secs(u64::from(timeout_s));
        loop {
            let body = self.read_log(&args.id).await?;
            if re.is_match(&body) {
                return Ok(());
            }
            if Instant::now() >= deadline {
                return Err(ProcessError::LogAssertion {
                    id: args.id.clone(),
                    reason: format!(
                        "pattern `{}` did not match any captured line within {}s",
                        args.pattern, timeout_s
                    ),
                }
                .into());
            }
            sleep(Duration::from_millis(100)).await;
        }
    }

    /// Implements the `assert_log_clean:` step. Reads the captured log and
    /// fails when any `deny` pattern matches a line that no `allow` pattern
    /// also matches.
    ///
    /// # Errors
    ///
    /// Mirrors [`Self::assert_log`] plus the deny/allow regex compilation paths.
    pub async fn assert_log_clean(&self, args: &AssertLogCleanArgs) -> Result<()> {
        let body = self.read_log(&args.id).await?;
        let deny_regexes = args
            .deny
            .iter()
            .map(|p| build_regex(&p.pattern, p.flags.as_deref()))
            .collect::<Result<Vec<_>>>()?;
        let allow_regexes = args
            .allow
            .iter()
            .map(|p| build_regex(&p.pattern, p.flags.as_deref()))
            .collect::<Result<Vec<_>>>()?;

        for (idx, line) in body.lines().enumerate() {
            let denied = deny_regexes.iter().any(|re| re.is_match(line));
            if !denied {
                continue;
            }
            let allowed = allow_regexes.iter().any(|re| re.is_match(line));
            if !allowed {
                return Err(ProcessError::LogAssertion {
                    id: args.id.clone(),
                    reason: format!("deny matched line {} (no allow exempt): {line}", idx + 1),
                }
                .into());
            }
        }
        Ok(())
    }

    fn handle_mut(&mut self, id: &str) -> Result<&mut ProcessHandle> {
        self.processes
            .get_mut(id)
            .ok_or_else(|| ProcessError::UnknownProcess { id: id.to_owned() }.into())
    }

    /// The captured log, decoded lossily: a server that prints one byte that
    /// is not UTF-8 still has every other line checked.
    async fn read_log(&self, id: &str) -> Result<String> {
        let handle = self
            .processes
            .get(id)
            .ok_or_else(|| ProcessError::UnknownProcess { id: id.to_owned() })?;
        let bytes = fs::read(&handle.log_path)
            .await
            .map_err(|source| RunnerError::Io {
                context: format!("read log for `{id}`"),
                source,
            })?;
        debug!(
            id = %id,
            path = %handle.log_path.display(),
            bytes = bytes.len(),
            "read captured log"
        );
        Ok(String::from_utf8_lossy(&bytes).into_owned())
    }
}

/// Wait for a stopped process's log pump and return the stdout it kept.
///
/// A pump that outlives [`LOG_PUMP_JOIN_TIMEOUT`] is aborted with a warning:
/// only a process that left the group can still hold the pipe, and the log
/// keeps what arrived. A pump that panicked is logged; one that stopped on an
/// I/O error fails, because the log it leaves is incomplete.
async fn join_pump(id: &str, pump: Option<LogPump>) -> Result<Vec<u8>> {
    let Some(mut pump) = pump else {
        return Ok(Vec::new());
    };
    match timeout(LOG_PUMP_JOIN_TIMEOUT, &mut pump).await {
        Ok(Ok(Ok(stdout))) => Ok(stdout),
        Ok(Ok(Err(source))) => Err(ProcessError::LogPump {
            id: id.to_owned(),
            source,
        }
        .into()),
        Ok(Err(join_err)) => {
            warn!(id, error = %join_err, "log pump task did not join cleanly");
            Ok(Vec::new())
        }
        Err(_) => {
            pump.abort();
            warn!(
                id,
                "a process outside the stopped group still holds the output pipe; the log keeps what arrived"
            );
            Ok(Vec::new())
        }
    }
}

#[cfg(test)]
#[path = "process_tests.rs"]
mod tests;
