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
// ABOUTME: The signals that stop a run — Ctrl-C, and SIGTERM or its Windows console events — and the future that resolves
// ABOUTME: when one arrives, so `main` drops the run (and every subprocess group it holds) instead of dying.

use std::fmt;
use std::io;

use tokio::select;
use tokio::signal::ctrl_c;
#[cfg(unix)]
use tokio::signal::unix::{SignalKind, signal};
#[cfg(windows)]
use tokio::signal::windows;

/// Base of the shell convention for a process stopped by a signal: it exits
/// `128 + <signal number>`, so Ctrl-C reads as 130 and SIGTERM as 143.
const EXIT_SIGNAL_BASE: u8 = 128;

/// A signal that stops a run before it finishes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum InterruptSignal {
    /// `SIGINT`: Ctrl-C at a terminal.
    Interrupt,
    /// `SIGTERM`: a CI runner cancelling the job, or `kill <pid>`. On Windows,
    /// Ctrl-Break, or the console closing or the session ending.
    Terminate,
}

impl InterruptSignal {
    /// The POSIX signal number.
    #[must_use]
    pub const fn number(self) -> u8 {
        match self {
            Self::Interrupt => 2,
            Self::Terminate => 15,
        }
    }

    /// The exit code a run stopped by this signal returns: `128 + number`,
    /// the code a shell reports for a process the signal killed.
    #[must_use]
    pub const fn exit_code(self) -> u8 {
        EXIT_SIGNAL_BASE + self.number()
    }
}

impl fmt::Display for InterruptSignal {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::Interrupt => "SIGINT",
            Self::Terminate => "SIGTERM",
        })
    }
}

/// Resolve with the first stopping signal the process receives.
///
/// # Errors
///
/// The [`io::Error`] installing a signal handler returns.
pub async fn next_interrupt() -> io::Result<InterruptSignal> {
    #[cfg(unix)]
    {
        let mut terminate = signal(SignalKind::terminate())?;
        select! {
            interrupted = ctrl_c() => interrupted.map(|()| InterruptSignal::Interrupt),
            _ = terminate.recv() => Ok(InterruptSignal::Terminate),
        }
    }
    // Windows has no SIGTERM: a console that is closed or a session that ends
    // is the request to stop, and Ctrl-Break the one a job runner sends.
    #[cfg(windows)]
    {
        let mut ctrl_break = windows::ctrl_break()?;
        let mut ctrl_close = windows::ctrl_close()?;
        let mut ctrl_shutdown = windows::ctrl_shutdown()?;
        select! {
            interrupted = ctrl_c() => interrupted.map(|()| InterruptSignal::Interrupt),
            _ = ctrl_break.recv() => Ok(InterruptSignal::Terminate),
            _ = ctrl_close.recv() => Ok(InterruptSignal::Terminate),
            _ = ctrl_shutdown.recv() => Ok(InterruptSignal::Terminate),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::InterruptSignal;

    #[test]
    fn exit_codes_follow_the_shell_convention() {
        assert_eq!(InterruptSignal::Interrupt.exit_code(), 130);
        assert_eq!(InterruptSignal::Terminate.exit_code(), 143);
        assert_eq!(InterruptSignal::Terminate.to_string(), "SIGTERM");
    }
}
