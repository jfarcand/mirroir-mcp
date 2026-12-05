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
// ABOUTME: The CLI knobs a `.mirroir/` run takes: lockfile freshness, what happens to `.build/`,
// ABOUTME: whether the run replays after composing, and whether `mirroir.local.yaml` is read.

use crate::mirroir::lock::LockfileMode;

/// What the run does with `.mirroir/.build/` before replaying.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ComposeMode {
    /// `--no-compose`: reuse the tree as it is.
    Reuse,
    /// The default: compose what is stale.
    #[default]
    Incremental,
    /// `--recompose`: compose every entry from scratch.
    Fresh,
}

/// Whether the run replays the composed samples.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum AfterCompose {
    /// The default: replay every composed sample.
    #[default]
    Replay,
    /// `--compose-only`: build the tree and stop.
    Stop,
}

/// Knobs passed from the CLI into [`crate::mirroir::run::run_mirroir`].
#[derive(Debug, Clone, Copy, Default)]
pub struct MirroirRunOptions {
    /// Lockfile freshness mode.
    pub lockfile_mode: LockfileMode,
    /// What happens to `.build/` before replaying.
    pub compose: ComposeMode,
    /// Whether the run replays after composing.
    pub after_compose: AfterCompose,
    /// When true, skip loading `mirroir.local.yaml`.
    pub no_local: bool,
}
