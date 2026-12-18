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
// ABOUTME: Drives the built binary through SIGTERM and Ctrl-C mid-run and checks the exit code and that
// ABOUTME: every process the scenario spawned — grandchildren included — is gone with the run.

//! Interrupt regression suite.
//!
//! A run stopped by a signal must exit `128 + <signal>` and leave nothing
//! behind: the scenario's server and whatever it forked are killed with their
//! process group when the run is dropped.

#![cfg(unix)]

use std::error::Error as StdError;
use std::fs;
use std::net::TcpListener;
use std::process::{Command, Stdio};
use std::result::Result as StdResult;
use std::thread::sleep;
use std::time::{Duration, Instant};

use nix::sys::signal::{Signal, kill};
use nix::unistd::Pid;
use tempfile::TempDir;

type TestResult = StdResult<(), Box<dyn StdError>>;

/// How long the forked helper waits before writing its marker: past the
/// signal, so a marker means the helper survived the run.
const HELPER_DELAY_S: u64 = 3;

fn interrupted_run(signal: Signal, expected_code: i32) -> TestResult {
    let dir = TempDir::new()?;
    let marker = dir.path().join("survived");
    let started = dir.path().join("started");
    // A port nothing listens on, so `wait_port` keeps the run alive.
    let dark_port = TcpListener::bind("127.0.0.1:0")?.local_addr()?.port();
    fs::write(
        dir.path().join("drift-defaults.yaml"),
        "version: 1\nfingerprint_similarity: { min: 0.85 }\n",
    )?;
    let scenario = dir.path().join("interrupt.yaml");
    fs::write(
        &scenario,
        format!(
            concat!(
                "version: 1\n",
                "name: interrupted\n",
                "steps:\n",
                "  - spawn:\n",
                "      id: server\n",
                "      command: \"/bin/sh -c 'touch {started}; (sleep {delay} && touch {marker}) & sleep 60'\"\n",
                "  - wait_port: {{ port: {port}, timeout_s: 60, expect: open }}\n",
            ),
            started = started.display(),
            marker = marker.display(),
            delay = HELPER_DELAY_S,
            port = dark_port,
        ),
    )?;
    let mut child = Command::new(env!("CARGO_BIN_EXE_mirroir-run"))
        .arg("--run-scenario")
        .arg(&scenario)
        .current_dir(dir.path())
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()?;
    let deadline = Instant::now() + Duration::from_secs(10);
    while !started.exists() {
        if Instant::now() >= deadline {
            child.kill()?;
            return Err("the scenario's server never started".into());
        }
        sleep(Duration::from_millis(50));
    }
    let pid = i32::try_from(child.id())?;
    kill(Pid::from_raw(pid), signal)?;
    let status = child.wait()?;
    assert_eq!(status.code(), Some(expected_code), "{status:?}");
    sleep(Duration::from_secs(HELPER_DELAY_S + 1));
    if marker.exists() {
        return Err("a process the scenario spawned outlived the interrupted run".into());
    }
    Ok(())
}

#[test]
fn sigterm_exits_143_and_leaves_no_process_behind() -> TestResult {
    interrupted_run(Signal::SIGTERM, 143)
}

#[test]
fn ctrl_c_exits_130_and_leaves_no_process_behind() -> TestResult {
    interrupted_run(Signal::SIGINT, 130)
}
