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
// ABOUTME: Structured error type for the `.mirroir/` consumer pipeline — discovery, resolve, lock, compose.
// ABOUTME: Converts into RunnerError via #[from]; every variant carries the fields its message needs.

use std::io;
use std::path::PathBuf;

use thiserror::Error;

/// Errors raised while driving a consumer repository's `.mirroir/` plan.
///
/// The `.mirroir/` pipeline — config discovery, archetype resolution, lockfile
/// freshness, compose, plan aggregation — owns this enum so
/// [`crate::error::RunnerError`] stays the runner-wide surface. Every variant
/// converts into [`crate::error::RunnerError::Mirroir`] through `#[from]`, so
/// `?` propagates them unchanged.
#[derive(Debug, Error)]
pub enum MirroirError {
    /// An archetype reference in `mirroir.yaml` could not be parsed.
    ///
    /// Valid forms: `<pack>/<name>[@<version>]`, `./<path>`, `user/<name>[@<version>]`.
    /// Bare `<name>` refs are rejected to eliminate pack/user collision ambiguity.
    #[error("invalid archetype reference `{value}`: {reason}")]
    InvalidArchetypeRef {
        /// The reference string from `mirroir.yaml`.
        value: String,
        /// Human-readable explanation of why parsing failed.
        reason: String,
    },

    /// A plan entry declares more than one archetype. An entry composes
    /// exactly one archetype into its `.build/<name>/` sample; one that names
    /// several is refused rather than composed from the first.
    #[error(
        "plan entry `{entry_name}` declares {count} archetypes; a plan entry composes exactly one"
    )]
    CompositionUnsupported {
        /// `name` field of the offending plan entry.
        entry_name: String,
        /// Number of archetypes declared.
        count: usize,
    },

    /// Two plan entries share a name. The name is the entry's
    /// `.mirroir/.build/<name>/` directory, so the second would overwrite the
    /// first's composed sample.
    #[error("plan entry name `{entry_name}` is declared twice; entry names must be unique")]
    DuplicatePlanEntry {
        /// The repeated name.
        entry_name: String,
    },

    /// A plan entry's name, or one of its flows, is not a single path
    /// component. Both become file names under `.mirroir/.build/`, so a `/`,
    /// a `\`, `.`, `..` or an empty value would write outside the entry's
    /// directory.
    #[error(
        "plan entry `{entry_name}`: {field} `{value}` must be one path component (no `/`, `\\`, `.` or `..`)"
    )]
    UnsafePlanEntryPath {
        /// The entry the value belongs to.
        entry_name: String,
        /// `name` or `flows`.
        field: &'static str,
        /// The refused value.
        value: String,
    },

    /// A plan entry has both `archetypes:` and `local:` set, or neither.
    /// Exactly one is required.
    #[error("plan entry `{entry_name}`: {reason}")]
    PlanEntryAmbiguous {
        /// `name` field of the offending plan entry.
        entry_name: String,
        /// "both archetypes and local set" or "neither archetypes nor local set".
        reason: String,
    },

    /// `mirroir-run` walked from `searched_from` to the filesystem root and
    /// never found a `.mirroir/mirroir.yaml`. Run inside a consumer repo, or
    /// pass `--config <PATH>` explicitly.
    #[error("no `.mirroir/mirroir.yaml` found walking up from `{searched_from}`")]
    ConfigNotFound {
        /// Starting directory of the walk.
        searched_from: PathBuf,
    },

    /// An archetype reference could not be resolved to a directory on disk.
    #[error("archetype `{reference}` not found (searched: {searched:?})")]
    ArchetypeNotFound {
        /// The reference string from `mirroir.yaml`.
        reference: String,
        /// Directories the resolver inspected.
        searched: Vec<PathBuf>,
    },

    /// A plan entry referenced a local sample that doesn't exist on disk.
    #[error("plan entry `{sample}` declared `local: {expected_path}` but the path does not exist")]
    SampleMissing {
        /// Plan entry name.
        sample: String,
        /// The resolved path that was missing.
        expected_path: PathBuf,
    },

    /// At least one sample in a `mirroir-run` invocation reported failures.
    #[error("mirroir plan: {failed} of {total} plan entries failed ({inconclusive} inconclusive)")]
    PlanFailures {
        /// Number of plan entries whose sample failed.
        failed: usize,
        /// How many of the `failed` failed only on inconclusive scenes.
        inconclusive: usize,
        /// Total plan entries accounted for, replayed or skipped.
        total: usize,
    },

    /// An archetype plan entry reached composition without the archetype
    /// its reference resolved to.
    #[error("compose failed for sample `{sample}`: its archetype was not resolved")]
    ArchetypeUnresolved {
        /// Plan entry name being composed.
        sample: String,
    },

    /// A plan entry's `flows:` names a flow its archetype has no scenario for.
    #[error(
        "compose failed for sample `{sample}`: flow `{flow}` is not provided by archetype `{archetype}` ({} missing)",
        path.display()
    )]
    FlowNotProvided {
        /// Plan entry name being composed.
        sample: String,
        /// The flow the entry names.
        flow: String,
        /// The archetype's manifest name.
        archetype: String,
        /// The scenario file the flow would live at.
        path: PathBuf,
    },

    /// The lockfile drifted from `mirroir.yaml` and the run mode is `--locked`.
    #[error("lockfile is stale relative to mirroir.yaml: {reason}")]
    LockfileStale {
        /// What drifted (ref added, ref removed, version changed, …).
        reason: String,
    },

    /// `--frozen` mode requires the lockfile to be present and not require
    /// network fetch; one of those conditions was violated.
    #[error("frozen mode violation: {reason}")]
    FrozenViolation {
        /// What violated the frozen invariant.
        reason: String,
    },

    /// `mirroir.lock` was expected but is missing. Run `mirroir-run` without
    /// `--locked` to regenerate, or commit a lockfile.
    #[error("mirroir.lock not found at `{path}` (required by --locked)")]
    LockfileMissing {
        /// Where the lockfile was expected.
        path: PathBuf,
    },

    /// The scenario set in effect selected none of the plan's entries, while
    /// other tiers do hold entries. The plan declares work; the invocation
    /// filtered all of it out, so there is nothing to replay and nothing to
    /// call a pass.
    #[error(
        "scenario set `{selected}` selected 0 of the plan's {total} entries; entries are declared under: {populated}. Name a set that covers them — `default_set:` in mirroir.yaml, or `--scenarios` on the command line"
    )]
    SelectionMatchedNothing {
        /// The set that was in effect: `must_pass`, `nice_to_pass`, or `all`.
        selected: String,
        /// Plan entries declared across every tier.
        total: usize,
        /// Comma-separated tiers that do hold entries.
        populated: String,
    },

    /// `mirroir.yaml` declares no plan entries in any tier. Unlike
    /// [`Self::SelectionMatchedNothing`] no scenario set can rescue this run —
    /// the config itself declares no work.
    #[error("`{config}` declares no plan entries; a run with nothing to replay is not a pass")]
    PlanEmpty {
        /// The `mirroir.yaml` that was loaded.
        config: PathBuf,
    },

    /// Every plan entry the scenario set selected is marked `skip: true`, so
    /// the run replayed no sample. The selection itself was valid — which is
    /// why [`Self::SelectionMatchedNothing`] did not fire — but a run that
    /// replayed nothing is not a pass.
    #[error(
        "none of the plan's {total} entries was replayed: every entry the scenario set selected is marked `skip: true`; a run that replayed nothing is not a pass. Remove `skip:` from an entry, or select a set that holds one without it"
    )]
    NothingReplayed {
        /// Plan entries accounted for, every one of them skipped.
        total: usize,
    },

    /// A fetched pack checkout is not an installable pack: no `INDEX.md`, a
    /// name or version that cannot be a directory, or a listed archetype that
    /// is missing or names itself differently. Nothing was installed.
    #[error("pack `{source_ref}` cannot be installed: {reason}")]
    PackInvalid {
        /// The git URL or path `pack install` was given.
        source_ref: String,
        /// What the checkout got wrong.
        reason: String,
    },

    /// The pack version is already installed from a different commit. An
    /// installed version is immutable — lockfiles pin its checksum — so the
    /// pack author bumps `pack_version`, or the stale directory is removed by
    /// hand before reinstalling.
    #[error(
        "`{directory}` already holds {installed}, not {incoming}; bump `pack_version` in the pack's INDEX.md, or remove that directory to replace it"
    )]
    PackVersionConflict {
        /// The installed pack-version directory.
        directory: PathBuf,
        /// What is installed there: its commit, or that it is no git checkout.
        installed: String,
        /// The commit `pack install` fetched.
        incoming: String,
    },

    /// `git` could not be started.
    #[error("cannot run `git {args}` in {cwd}")]
    GitSpawn {
        /// The arguments, space-joined.
        args: String,
        /// The directory git was run in.
        cwd: PathBuf,
        /// Why the spawn failed.
        #[source]
        source: io::Error,
    },

    /// `git` ran and failed: a non-zero exit, a signal, or no exit within
    /// its deadline (it was then killed with its process group).
    #[error("`git {args}` in {cwd} ended with {outcome}: {stderr}")]
    GitFailed {
        /// The arguments, space-joined.
        args: String,
        /// The directory git was run in.
        cwd: PathBuf,
        /// How it ended: `exit code 128`, a signal, or the missed deadline.
        outcome: String,
        /// What git printed on stderr, trimmed.
        stderr: String,
    },

    /// A directory that should be the root of a git checkout has no `.git`.
    #[error("{dir} is not a git checkout root")]
    NotACheckout {
        /// The directory.
        dir: PathBuf,
    },

    /// `HOME` environment variable is not set; can't locate `~/.mirroir/`.
    #[error("cannot resolve user home directory ($HOME is unset)")]
    HomeDirUnavailable,
}
