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
// ABOUTME: The C ABI the Swift binary calls: the only file of the crate allowed unsafe code.
// ABOUTME: Converts C types and delegates to app.rs; no Rust-allocated memory crosses it, so nothing is freed.

//! The C ABI of the terminal app (`include/mirroir_relay_tui.h` on the Swift side).
//!
//! Swift calls Rust, never the other way: JSON goes in, codes and actions come back by value,
//! messages as static strings. The exported names are listed in `exported_symbols.txt`.
#![allow(unsafe_code)]
#![deny(
    clippy::undocumented_unsafe_blocks,
    clippy::multiple_unsafe_ops_per_block
)]

use std::ffi::{CStr, c_char};

use crate::app;
use crate::error::{CODE_OK, Result, message_for_code};
use crate::terminal;

/// The ABI version; Swift refuses a library whose version differs and prints the manual steps.
pub const ABI_VERSION: u32 = 1;

/// An action as C sees it: `mirroir_relay_tui_action`.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RawAction {
    /// The action kind (`keys::KIND_*`).
    pub kind: u32,
    /// A row, a copy target or an error code, by kind; 0 when unused.
    pub index: u32,
}

fn status(result: Result<()>) -> i32 {
    result.map_or_else(|error| error.code(), |()| CODE_OK)
}

/// The ABI version of this library.
#[unsafe(no_mangle)]
pub extern "C" fn mirroir_relay_tui_abi_version() -> u32 {
    ABI_VERSION
}

/// Opens the terminal app; `flags` is a set of `OPEN_FLAG_*` bits.
///
/// Returns 0, or `NOT_A_TERMINAL`, `DUMB_TERMINAL`, `TERMINAL_ERROR`, `ALREADY_OPEN`, `BAD_FLAGS`.
#[unsafe(no_mangle)]
pub extern "C" fn mirroir_relay_tui_open(flags: u32) -> i32 {
    status(app::open(flags))
}

/// Draws a JSON snapshot.
///
/// Returns 0, or `NULL_STATE`, `BAD_STATE`, `NOT_OPEN`, `TERMINAL_ERROR`.
///
/// # Safety
/// `state_json` must be null or point to a NUL-terminated string that stays valid and unchanged
/// for the duration of the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mirroir_relay_tui_draw(state_json: *const c_char) -> i32 {
    let json = if state_json.is_null() {
        None
    } else {
        // SAFETY: the pointer is not null (checked above), and the caller guarantees it points to
        // a NUL-terminated string that outlives this call; the CStr is only read before returning.
        Some(unsafe { CStr::from_ptr(state_json) })
    };
    draw_state(json)
}

/// The safe half of [`mirroir_relay_tui_draw`]: `None` stands for a null pointer.
#[must_use]
pub fn draw_state(json: Option<&CStr>) -> i32 {
    status(app::draw(json.map(CStr::to_bytes)))
}

/// Waits up to `timeout_ms` for a key; kind 0 on timeout.
#[unsafe(no_mangle)]
pub extern "C" fn mirroir_relay_tui_next_action(timeout_ms: u32) -> RawAction {
    let action = app::next_action(timeout_ms);
    RawAction {
        kind: action.kind(),
        index: action.index(),
    }
}

/// Closes the terminal app and restores the terminal. Returns 0 or `NOT_OPEN`.
#[unsafe(no_mangle)]
pub extern "C" fn mirroir_relay_tui_close() -> i32 {
    status(app::close())
}

/// Restores the terminal. Idempotent; takes no session lock, waits only for crossterm's mode
/// lock and stdout. Call it from a normal thread such as Swift's signal queue, not from an async
/// signal handler.
#[unsafe(no_mangle)]
pub extern "C" fn mirroir_relay_tui_restore() {
    terminal::restore();
}

/// The static, NUL-terminated message of an error code. Never null; never freed.
#[unsafe(no_mangle)]
pub extern "C" fn mirroir_relay_tui_error_message(code: i32) -> *const c_char {
    message_for_code(code).as_ptr()
}
