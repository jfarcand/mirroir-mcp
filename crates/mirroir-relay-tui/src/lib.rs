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
// ABOUTME: The library root of mirroir-relay-tui: the screens of `mirroir-mcp relay`.
// ABOUTME: Swift links the staticlib through ffi.rs; the tests and the preview binary use the rlib.

//! Draws the `mirroir-mcp relay` terminal app from a JSON snapshot and maps keys to actions.
//!
//! Swift owns the loop and every operation: it sends a [`state::State`] as JSON on each draw and
//! asks for the next [`keys::Action`]. Rust keeps only the last snapshot, the selection and the
//! terminal. No secret crosses: the enrolment token, the device code and the bearer token stay in
//! Swift.

pub mod app;
pub mod error;
pub mod ffi;
pub mod keys;
pub mod samples;
pub mod screens;
pub mod session;
pub mod state;
pub mod terminal;
pub mod theme;
