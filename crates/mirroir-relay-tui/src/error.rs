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
// ABOUTME: TuiError, the crate's one error type, with the stable i32 codes the C ABI returns.
// ABOUTME: Each code has a static message; Swift reads it through mirroir_relay_tui_error_message.

//! The crate's error type and the stable codes of the C ABI.

use std::error::Error as StdError;
use std::ffi::CStr;
use std::io;
use std::result::Result as StdResult;
use std::str::Utf8Error;

use thiserror::Error;

/// `Result` alias used throughout the crate.
pub type Result<T> = StdResult<T, TuiError>;

/// The code returned for success.
pub const CODE_OK: i32 = 0;
/// stdin or stdout is not a terminal.
pub const CODE_NOT_A_TERMINAL: i32 = 1;
/// `TERM` is unset or `dumb`.
pub const CODE_DUMB_TERMINAL: i32 = 2;
/// The terminal refused an operation (raw mode, alternate screen, a write or a read).
pub const CODE_TERMINAL_ERROR: i32 = 3;
/// `draw` received a null state pointer.
pub const CODE_NULL_STATE: i32 = 4;
/// `draw` received a state that is not valid UTF-8 JSON of the snapshot shape.
pub const CODE_BAD_STATE: i32 = 5;
/// `draw`, `next_action` or `close` was called with no open session.
pub const CODE_NOT_OPEN: i32 = 6;
/// `open` was called while a session is already open.
pub const CODE_ALREADY_OPEN: i32 = 7;
/// `open` received flag bits it does not know.
pub const CODE_BAD_FLAGS: i32 = 8;

/// Every error the terminal app produces.
#[derive(Debug, Error)]
pub enum TuiError {
    /// stdin or stdout is not a terminal, so there is nothing to draw on.
    #[error("stdin or stdout is not a terminal")]
    NotATerminal,
    /// `TERM` is unset or names the `dumb` terminal.
    #[error("TERM is unset or dumb")]
    DumbTerminal,
    /// The terminal refused an operation.
    #[error("terminal {operation} failed")]
    Terminal {
        /// What was being done: "raw mode", "alternate screen", "draw", "read".
        operation: &'static str,
        /// The underlying failure.
        #[source]
        source: io::Error,
    },
    /// The drawing backend refused a frame.
    #[error("drawing the frame failed")]
    Backend {
        /// The backend's own error.
        #[source]
        source: Box<dyn StdError + Send + Sync>,
    },
    /// `draw` received a null pointer.
    #[error("the state pointer is null")]
    NullState,
    /// The state bytes are not UTF-8.
    #[error("the state is not UTF-8")]
    StateNotUtf8 {
        /// Where the bytes stop being UTF-8.
        #[source]
        source: Utf8Error,
    },
    /// The state is not JSON of the snapshot shape.
    #[error("the state is not a valid snapshot")]
    BadState {
        /// The parser's error, naming the line and column.
        #[source]
        source: serde_json::Error,
    },
    /// No session is open.
    #[error("the terminal app is not open")]
    NotOpen,
    /// A session is already open.
    #[error("the terminal app is already open")]
    AlreadyOpen,
    /// `open` received unknown flag bits.
    #[error("unknown open flags {flags:#x}")]
    BadFlags {
        /// The bits that are not defined.
        flags: u32,
    },
}

impl TuiError {
    /// The stable code the C ABI returns for this error.
    #[must_use]
    pub const fn code(&self) -> i32 {
        match self {
            Self::NotATerminal => CODE_NOT_A_TERMINAL,
            Self::DumbTerminal => CODE_DUMB_TERMINAL,
            Self::Terminal { .. } | Self::Backend { .. } => CODE_TERMINAL_ERROR,
            Self::NullState => CODE_NULL_STATE,
            Self::StateNotUtf8 { .. } | Self::BadState { .. } => CODE_BAD_STATE,
            Self::NotOpen => CODE_NOT_OPEN,
            Self::AlreadyOpen => CODE_ALREADY_OPEN,
            Self::BadFlags { .. } => CODE_BAD_FLAGS,
        }
    }

    /// Whether this error ends the open session: only a terminal or backend failure does, since
    /// the screen can no longer be trusted. A refused snapshot keeps the session and its last
    /// frame, so Swift can send a good one.
    #[must_use]
    pub const fn ends_session(&self) -> bool {
        matches!(self, Self::Terminal { .. } | Self::Backend { .. })
    }
}

/// The static, NUL-terminated message for a code; unknown codes get a generic one.
#[must_use]
pub const fn message_for_code(code: i32) -> &'static CStr {
    match code {
        CODE_OK => c"ok",
        CODE_NOT_A_TERMINAL => c"stdin or stdout is not a terminal",
        CODE_DUMB_TERMINAL => c"TERM is unset or dumb",
        CODE_TERMINAL_ERROR => c"the terminal refused an operation",
        CODE_NULL_STATE => c"the state pointer is null",
        CODE_BAD_STATE => c"the state is not a valid snapshot",
        CODE_NOT_OPEN => c"the terminal app is not open",
        CODE_ALREADY_OPEN => c"the terminal app is already open",
        CODE_BAD_FLAGS => c"unknown open flags",
        _ => c"unknown error code",
    }
}
