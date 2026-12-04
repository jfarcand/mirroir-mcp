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
// ABOUTME: Errors of the process target — spawn, kill, cleanup, wait_port, and the log assertions.
// ABOUTME: Wrapped by RunnerError::Process through a transparent #[from], like the other domain enums.

use std::io;

use thiserror::Error;

/// A process-target step that could not run, or whose check failed.
#[derive(Debug, Error)]
pub enum ProcessError {
    /// `spawn` step could not start the requested subprocess.
    #[error("spawn `{id}` failed: command `{command}`")]
    Spawn {
        /// Scenario-supplied identifier for the subprocess.
        id: String,
        /// The command line that was attempted (already env-substituted).
        command: String,
        /// Underlying I/O error from `tokio::process::Command::spawn`.
        #[source]
        source: io::Error,
    },

    /// A `spawn:` or `cleanup:` command line that does not tokenize: an
    /// unbalanced quote or a trailing escape.
    #[error("`{id}`: command `{command}` does not tokenize")]
    CommandLine {
        /// Subprocess identifier.
        id: String,
        /// The command line as written.
        command: String,
        /// What the tokenizer refused.
        #[source]
        source: shell_words::ParseError,
    },

    /// A `spawn:` or `cleanup:` command line with no program in it.
    #[error("`{id}`: the command line is empty")]
    EmptyCommand {
        /// Subprocess identifier.
        id: String,
    },

    /// `kill` / `wait` against a previously-spawned subprocess failed.
    #[error("kill/wait on `{id}` failed: {context}")]
    Control {
        /// Subprocess identifier.
        id: String,
        /// Short phrase describing which control operation tripped.
        context: &'static str,
        /// Underlying I/O error.
        #[source]
        source: io::Error,
    },

    /// The task copying a subprocess's output into its log stopped on an
    /// I/O error, so the log a later `assert_log:` reads is incomplete.
    #[error("copying the output of `{id}` into its log failed")]
    LogPump {
        /// Subprocess identifier.
        id: String,
        /// Underlying I/O error.
        #[source]
        source: io::Error,
    },

    /// Step referenced a subprocess id that the registry has never seen.
    #[error("no spawned process registered under id `{id}`")]
    UnknownProcess {
        /// The unknown identifier.
        id: String,
    },

    /// `spawn` step asked for an id that is already live in the registry.
    #[error("subprocess id `{id}` is already registered (call `kill` first)")]
    DuplicateProcessId {
        /// The conflicting identifier.
        id: String,
    },

    /// `spawn` step declared neither a `command:` nor a `from: SAMPLE.md` source.
    #[error("spawn `{id}` declared no command and no `from:` source")]
    SpawnMissingSource {
        /// The subprocess identifier whose spawn args were under-specified.
        id: String,
    },

    /// A scenario used `spawn: { from: SAMPLE.md }` in a mode where no sample
    /// context is available (typically `--run-scenario`, which is single-file).
    #[error(
        "spawn `{id}` requested `from: SAMPLE.md` but no sample context is active (use `--sample` mode)"
    )]
    SpawnFromSampleNoContext {
        /// The subprocess id whose spawn args needed manifest resolution.
        id: String,
    },

    /// A `spawn:` run to completion outlived its `timeout_s`; its process
    /// group was killed.
    #[error(
        "spawn `{id}` did not exit within its {timeout_s}s timeout; its process group was killed"
    )]
    Timeout {
        /// Subprocess identifier.
        id: String,
        /// The ceiling it exceeded, in seconds.
        timeout_s: u32,
    },

    /// A `spawn:` run to completion exited with a status other than its
    /// `expect_exit`.
    #[error("spawn `{id}` exited with {actual}, expected exit code {expected}")]
    UnexpectedExit {
        /// Subprocess identifier.
        id: String,
        /// The exit code the step required.
        expected: i32,
        /// How the process ended: `exit code N`, or the signal that killed it.
        actual: String,
    },

    /// A `kill:` step's `cleanup:` command failed or exited non-zero.
    #[error("cleanup `{command}` for `{id}` exited with {actual}")]
    CleanupFailed {
        /// Subprocess identifier the cleanup belongs to.
        id: String,
        /// The cleanup command line, as run.
        command: String,
        /// How it ended: `exit code N`, the signal that killed it, or `a timeout`.
        actual: String,
    },

    /// `wait_port` step did not see the expected port state before its deadline.
    #[error("wait_port {port} (expect {expect}) timed out after {timeout_s}s")]
    WaitPortTimeout {
        /// TCP port that was being probed.
        port: u16,
        /// Configured timeout in seconds.
        timeout_s: u32,
        /// Expected state at the deadline (`open` or `closed`).
        expect: &'static str,
    },

    /// `assert_log` / `assert_log_clean` step found the log in the wrong shape.
    #[error("log assertion on `{id}` failed: {reason}")]
    LogAssertion {
        /// Subprocess identifier whose log was being inspected.
        id: String,
        /// Why the assertion failed (e.g. "pattern not found", "deny matched").
        reason: String,
    },

    /// A regex flag string from the YAML used an unsupported character.
    #[error("invalid regex flags `{flags}`: unsupported flag `{flag}`")]
    RegexFlags {
        /// The offending flag string.
        flags: String,
        /// The flag character no regex option matches.
        flag: char,
    },
}
