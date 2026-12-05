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
// ABOUTME: Stream plumbing of the process target — the spawn log pump that copies stdout and stderr
// ABOUTME: into one log file, and the assert_log regex with its flags.

use std::io;
use std::path::PathBuf;

use regex::{Regex, RegexBuilder};
use tokio::fs;
use tokio::io::{AsyncBufReadExt, AsyncRead, AsyncWriteExt, BufReader};
use tokio::process::{ChildStderr, ChildStdout};

use crate::error::{Result, RunnerError};
use crate::target::process_error::ProcessError;

/// Whether the stdout pump keeps what it copies, for a `capture_stdout:`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StdoutCapture {
    /// Copy into the log only.
    Discard,
    /// Copy into the log and return the bytes.
    Keep,
}

/// Pump stdout + stderr from a running child into a single log file, line by
/// line. Returns what stdout carried when `capture` is [`StdoutCapture::Keep`],
/// and nothing otherwise.
///
/// # Errors
///
/// Propagates any I/O error from opening, reading, or writing the log file.
pub async fn pump_streams(
    stdout: ChildStdout,
    stderr: ChildStderr,
    log_path: PathBuf,
    capture: StdoutCapture,
) -> io::Result<Vec<u8>> {
    let out = tokio::spawn(pump_one(stdout, log_path.clone(), capture));
    let err = tokio::spawn(pump_one(stderr, log_path, StdoutCapture::Discard));
    let out_res = out.await.map_err(io::Error::other)?;
    let err_res = err.await.map_err(io::Error::other)?;
    err_res?;
    out_res
}

async fn pump_one<R>(stream: R, log_path: PathBuf, capture: StdoutCapture) -> io::Result<Vec<u8>>
where
    R: AsyncRead + Unpin,
{
    let mut file = fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(&log_path)
        .await?;
    let mut reader = BufReader::new(stream);
    let mut kept = Vec::new();
    let mut buf = Vec::new();
    loop {
        buf.clear();
        let n = reader.read_until(b'\n', &mut buf).await?;
        if n == 0 {
            break;
        }
        file.write_all(&buf).await?;
        file.flush().await?;
        if capture == StdoutCapture::Keep {
            kept.extend_from_slice(&buf);
        }
    }
    Ok(kept)
}

/// Build a `regex::Regex` from a pattern + optional POSIX-style flag string.
///
/// Supported flags: `i` case-insensitive, `m` multi-line, `s` dot-matches-newline,
/// `x` ignore-whitespace, `U` swap-greed. Anything else returns
/// [`ProcessError::RegexFlags`].
///
/// # Errors
///
/// * [`ProcessError::RegexFlags`] on an unsupported flag character.
/// * [`RunnerError::RegexCompile`] when the pattern is invalid.
pub fn build_regex(pattern: &str, flags: Option<&str>) -> Result<Regex> {
    let mut builder = RegexBuilder::new(pattern);
    if let Some(flag_str) = flags {
        for c in flag_str.chars() {
            match c {
                'i' => {
                    builder.case_insensitive(true);
                }
                'm' => {
                    builder.multi_line(true);
                }
                's' => {
                    builder.dot_matches_new_line(true);
                }
                'x' => {
                    builder.ignore_whitespace(true);
                }
                'U' => {
                    builder.swap_greed(true);
                }
                other => {
                    return Err(ProcessError::RegexFlags {
                        flags: flag_str.to_owned(),
                        flag: other,
                    }
                    .into());
                }
            }
        }
    }
    builder.build().map_err(|source| RunnerError::RegexCompile {
        pattern: pattern.to_owned(),
        source,
    })
}
