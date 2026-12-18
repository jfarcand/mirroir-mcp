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
// ABOUTME: Structured error type for the mirroir-run binary — typed variants only, no untyped errors.
// ABOUTME: Every fallible operation returns Result<T, RunnerError> built from thiserror variants.

use std::error::Error as StdError;
use std::fmt;
use std::io;
use std::ops::RangeInclusive;
use std::path::PathBuf;
use std::result::Result as StdResult;

use thiserror::Error;

use crate::compile::error::PlaywrightError;
use crate::compile::report_error::ReportError;
use crate::cross_surface_error::CrossSurfaceError;
use crate::http_error::HttpError;
use crate::interrupt::InterruptSignal;
use crate::ios_error::IosError;
use crate::maestro::error::MaestroError;
use crate::mirroir::error::MirroirError;
use crate::oracle::error::OracleError;
use crate::parser::step::TargetKind;
use crate::parser::version::{ArtifactKind, SchemaVersion};
use crate::scene_error::SceneError;
use crate::target::process_error::ProcessError;

/// `Result` alias used throughout the `mirroir-run` binary.
///
/// All fallible operations propagate [`RunnerError`] via `?`. No untyped error macros
/// and no catch-all result alias: an underlying failure rides as a `#[source]`,
/// and a `String` field carries context for a reader — what was being done, or
/// the reason a step or value was refused — never a stringified cause.
pub type Result<T> = StdResult<T, RunnerError>;

/// All errors the runner produces.
///
/// Each variant carries enough context for both human-readable display via
/// [`std::fmt::Display`] and downstream programmatic handling (e.g. CLI exit
/// codes, structured logging fields). Every variant is constructed somewhere in
/// the crate — there is no blanket `dead_code` allow masking unused variants.
#[derive(Debug, Error)]
pub enum RunnerError {
    /// A regex pattern failed to compile.
    #[error("regex compilation failed for `{pattern}`")]
    RegexCompile {
        /// Short identifier for the pattern that failed (e.g. `"env-substitution"`).
        pattern: String,
        /// Underlying error from the `regex` crate.
        #[source]
        source: regex::Error,
    },

    /// YAML deserialization failed.
    #[error("YAML parse failed for {file}")]
    YamlParse {
        /// Path or label of the YAML document that failed.
        file: String,
        /// Underlying error from `serde_norway`.
        #[source]
        source: serde_norway::Error,
    },

    /// A `<scenario>.compiled.json` screen reference exists but is not a
    /// compiled skill. A reference that cannot be read cannot be compared
    /// against, so the run refuses rather than skipping the screen check.
    #[error("failed to load the compiled screen reference at {}", path.display())]
    CompiledParse {
        /// Path to the offending compiled file.
        path: PathBuf,
        /// Underlying JSON error.
        #[source]
        source: serde_json::Error,
    },

    /// Filesystem or other I/O operation failed.
    #[error("I/O error: {context}")]
    Io {
        /// What the runner was attempting when the I/O failed.
        context: String,
        /// Underlying [`std::io::Error`].
        #[source]
        source: io::Error,
    },

    /// A document the runner writes could not be encoded as JSON.
    #[error("failed to encode {context} as JSON")]
    JsonEncode {
        /// What was being encoded.
        context: &'static str,
        /// Underlying `serde_json` error.
        #[source]
        source: serde_json::Error,
    },

    /// A loaded artifact declares a major `version` this binary does not support.
    #[error("unsupported {artifact} version {found} at {path} (supported majors: {supports:?})")]
    UnsupportedVersion {
        /// Which artifact.
        artifact: ArtifactKind,
        /// Path or label of the file.
        path: String,
        /// Version the artifact declares.
        found: SchemaVersion,
        /// Inclusive range of majors the binary supports.
        supports: RangeInclusive<u32>,
    },

    /// A loaded artifact at a minor this binary knows carries keys its schema
    /// does not define — a typo, refused rather than silently dropped.
    #[error("unknown {artifact} key(s) at {path}: {}", keys.join(", "))]
    UnknownFields {
        /// Which artifact.
        artifact: ArtifactKind,
        /// Path or label of the file.
        path: String,
        /// Dotted key paths (`steps.0.tap.lable`) the schema does not define.
        keys: Vec<String>,
    },

    /// `mirroir-run accept` was invoked in a CI environment.
    ///
    /// Accept re-records every baseline from what the run observed — it is a
    /// person saying the new output is correct. A CI job that could do that
    /// would bless its own regressions, so the refusal is structural rather
    /// than a documented convention.
    #[error(
        "`mirroir-run accept` refuses to run in CI ({variable} is set): accepting a baseline is a human review, and a job that accepts its own drift reports green forever"
    )]
    AcceptRefusedInCi {
        /// The CI environment variable that was found set.
        variable: String,
    },

    /// The run was stopped by a signal — Ctrl-C (`SIGINT`) or `SIGTERM` —
    /// before it finished. Every subprocess the run started has been killed
    /// with its process group by the time this is reported. Exits
    /// `128 + <signal number>`: 130 for `SIGINT`, 143 for `SIGTERM`.
    #[error("interrupted by {signal}; the run's subprocesses were stopped")]
    Interrupted {
        /// The signal that stopped the run.
        signal: InterruptSignal,
    },

    /// The command line combined options in a way the argument parser does
    /// not catch on its own.
    #[error("invalid invocation: {reason}")]
    Usage {
        /// What was wrong with the invocation.
        reason: &'static str,
    },

    /// `SAMPLE.md` had no fenced `yaml` code block to parse as the manifest.
    #[error("SAMPLE.md at `{path}` has no fenced yaml block")]
    SampleMissingYaml {
        /// Filesystem path of the offending `SAMPLE.md`.
        path: String,
    },

    /// A `- report: fail` step declared the scenario a failure. The verdict is
    /// the scenario author's, and the runner honors it rather than walking past
    /// the step.
    #[error("scenario `{scenario}` declared the `fail` verdict via a report: step")]
    ScenarioReportedFailure {
        /// Name of the scenario that declared the failure.
        scenario: String,
    },

    /// The scenario finished without the runner evaluating anything: every step
    /// was lifecycle-only (`kill:`) or a note (`remember:`). A run that checked
    /// nothing about the system under test is not a pass.
    #[error(
        "scenario `{scenario}` evaluated nothing ({steps} steps, none of them a check on the system under test)"
    )]
    ScenarioNothingEvaluated {
        /// Name of the scenario.
        scenario: String,
        /// How many steps the scenario declared.
        steps: usize,
    },

    /// A `condition:` step: nothing here evaluates `if_visible` — not the
    /// runner, not Playwright, not `mirroir-mcp test` (it is AI-only there).
    /// As a hook it would run neither branch and let the scenario pass on its
    /// other steps, so the plan refuses it.
    #[error(
        "step {index} (`condition` on {if_visible:?}) has no evaluator: no executor here checks `if_visible`, so neither branch would run. Write the branch the run must take as plain steps"
    )]
    ConditionHasNoEvaluator {
        /// Index of the `condition:` step, as the file reads.
        index: usize,
        /// The label the condition would have checked.
        if_visible: String,
    },

    /// At least one `must_pass` scenario in a `--sample` run reported FAIL.
    ///
    /// `first_error` carries the first failing scenario's own message so the
    /// locator, status code, or judge score that actually failed reaches the
    /// run summary instead of a bare count.
    #[error(
        "sample run: {failed} of {total} scenarios failed ({inconclusive} inconclusive); first failure: {first_error}"
    )]
    SampleScenarioFailures {
        /// Number of scenarios that returned `Err`.
        failed: usize,
        /// How many of the `failed` were inconclusive scenes.
        inconclusive: usize,
        /// Total scenarios attempted in the run.
        total: usize,
        /// Display text of the first scenario failure, verbatim.
        first_error: String,
    },

    /// The scenario set in effect names none of the sample's scenarios, while
    /// other tiers of its `SAMPLE.md` do declare some. The sample declares
    /// work; the invocation filtered all of it out, so nothing would replay
    /// and there is nothing to call a pass.
    #[error(
        "sample `{sample_dir}`: scenario set `{selected}` selected 0 of the SAMPLE.md's {total} scenarios; they are declared under: {populated}. Name a set that covers them — `--scenarios` on the command line, or `default_set:` in mirroir.yaml"
    )]
    SampleSetMatchedNothing {
        /// Directory whose `SAMPLE.md` was read.
        sample_dir: PathBuf,
        /// The set that was in effect: `must_pass`, `nice_to_pass`, or `all`.
        selected: String,
        /// Scenarios the manifest declares across every tier.
        total: usize,
        /// Comma-separated tiers that do declare scenarios.
        populated: String,
    },

    /// The sample's `SAMPLE.md` declares no scenario in any tier. Unlike
    /// [`Self::SampleSetMatchedNothing`] no scenario set can rescue this run —
    /// the manifest itself declares no work.
    #[error(
        "sample `{sample_dir}`: SAMPLE.md declares no scenarios in any tier; a sample that replays nothing is not a pass"
    )]
    SampleDeclaresNoScenarios {
        /// Directory whose `SAMPLE.md` was read.
        sample_dir: PathBuf,
    },

    /// A `baselines/*.ios.txt` the sample commits that no scenario its
    /// `SAMPLE.md` declares names in `cross_surface.response_files`. That
    /// suffix marks a capture from a surface this binary drives no executor
    /// for, so the only thing that ever reads one is the step comparing it:
    /// unnamed, it is read by nothing and the sample reports green with the
    /// parity gate it was captured for absent. A baseline a declared scenario
    /// names, on a run whose scenario set left that scenario out, is logged
    /// rather than refused — the tier is the invocation's choice.
    #[error(
        "sample `{sample_dir}`: `{baseline}` is compared by none of the {scenarios} scenario(s) `SAMPLE.md` declares; a captured surface no scenario names is read by nothing"
    )]
    SampleBaselineUnreferenced {
        /// Directory whose `baselines/` holds the file.
        sample_dir: PathBuf,
        /// The unreferenced baseline, as `baselines/<file>`.
        baseline: String,
        /// How many scenarios the manifest declares across both tiers.
        scenarios: usize,
    },

    /// A device step sits outside the block its surface opened. Each block
    /// compiles to exactly one invocation — Playwright for `web`, mirroir-mcp
    /// for `ios` — so a second run of device steps would execute out of the
    /// order the file reads, in a fresh session.
    #[error(
        "scenario splits its {surface} steps: step {index} (`{kind}`) resumes {surface} work after step {block_end} ended the {surface} block and step `{separator_kind}` ran on the runner side. Each block runs as one invocation — move every {surface} step into a single adjacent run"
    )]
    BlockNotContiguous {
        /// Index of the offending device step (0-based, as the file reads).
        index: usize,
        /// Step kind at `index`.
        kind: &'static str,
        /// The surface of the block that already ended.
        surface: TargetKind,
        /// Index of the last step of that block.
        block_end: usize,
        /// Kind of the runner-side step that ended the block.
        separator_kind: &'static str,
    },

    /// A `target:` step names a surface this binary has no executor for.
    /// `web` runs through Playwright and `ios` through mirroir-mcp; `macos`
    /// windows are driven by `mirroir-mcp test` directly, and `process` /
    /// `http` work is carried by the steps themselves rather than by a
    /// surface declaration.
    #[error(
        "step {index} declares `target: {{ kind: {kind} }}`, which mirroir-run has no executor for. `web` blocks run through Playwright and `ios` blocks through mirroir-mcp; a `macos` window is driven by `mirroir-mcp test` directly, and subprocess and REST work needs no `target:` at all, because `spawn:`, `kill:` and `http:` steps dispatch in Rust on their own"
    )]
    NoExecutorForTargetKind {
        /// Index of the `target:` step, as the file reads.
        index: usize,
        /// The surface kind it declared.
        kind: TargetKind,
    },

    /// An `ios` block runs through mirroir-mcp, which drives iPhone Mirroring
    /// — a macOS application. On any other host the block cannot run, and it
    /// is refused rather than skipped: a skipped block is a silent pass.
    #[error(
        "step {index} declares `target: {{ kind: ios }}`, which runs through mirroir-mcp and iPhone Mirroring on a macOS host; this host is not macOS"
    )]
    IosNeedsMacosHost {
        /// Index of the `target:` step, as the file reads.
        index: usize,
    },

    /// A scenario declares the same surface twice. Each surface runs as one
    /// invocation; a second block of it would start a fresh session, silently
    /// discarding the first one's state.
    #[error(
        "step {index} declares a second `target: {{ kind: {surface} }}`; step {first} already opened this scenario's {surface} block. A second invocation would start a fresh session, silently discarding the first one's state"
    )]
    SurfaceDeclaredTwice {
        /// The surface declared twice.
        surface: TargetKind,
        /// Index of the `target:` step that already opened it.
        first: usize,
        /// Index of the second declaration, as the file reads.
        index: usize,
    },

    /// A scenario's web steps have no browser to run in. They compile to one
    /// Playwright invocation, and the `target: { kind: web, ... }` step that
    /// opens the web block is what tells that invocation which browsers to
    /// start and where to navigate.
    #[error(
        "scenario has no `target: {{ kind: web, ... }}` step opening its web block (first step is `{first_step}`, declared target kind: {declared}). Web steps compile to a Playwright invocation and need a browser to run in"
    )]
    NoWebTarget {
        /// Kind of the scenario's first step, as the file reads.
        first_step: &'static str,
        /// The surface the scenario did declare, spelled as the file spells
        /// it, or `none` when it declared no `target:` at all.
        declared: &'static str,
    },

    /// A step the runner-side dispatcher has no executor for reached it. Device
    /// steps belong to their block's single invocation, and the plan refuses a
    /// step nothing evaluates; reaching this means the execution plan and the
    /// dispatcher disagree.
    #[error(
        "step {index} (`{kind}`) reached the runner-side dispatcher, which has no executor for it; the plan routes it to a device block or refuses it"
    )]
    BlockStepOutsideBlock {
        /// Index of the step, as the file reads.
        index: usize,
        /// Step kind at `index`.
        kind: &'static str,
    },

    /// A `measure:` step declared a `max_seconds` budget the observed latency
    /// exceeded.
    #[error("measure `{name}` took {observed_s:.3}s, over its {max_seconds:.3}s budget")]
    MeasureBudgetExceeded {
        /// The measure step's `name`.
        name: String,
        /// Observed latency in seconds, from the Playwright attachment.
        observed_s: f64,
        /// Declared ceiling in seconds.
        max_seconds: f64,
    },

    /// A `measure:` step ran inside the web block but the invocation's
    /// `mirroir-captures` attachment carried no timing for it.
    #[error("measure `{name}` recorded no timing in the `mirroir-captures` attachment")]
    MeasureNotCaptured {
        /// The measure step's `name`.
        name: String,
    },

    /// `std::fmt::Write` failure while building emitter output. Theoretically
    /// unreachable when writing to `String`, but typed for `?`-propagation.
    #[error("internal formatting error")]
    Format(#[from] fmt::Error),

    /// A `cross_surface:` parity-gate failure — its captures, files, or verdict.
    #[error(transparent)]
    CrossSurface(#[from] CrossSurfaceError),

    /// An `ios` block that could not be written in mirroir-mcp's dialect or run.
    #[error(transparent)]
    Ios(#[from] IosError),

    /// A process-target step failure — spawn, kill, cleanup, `wait_port:` or
    /// a log assertion.
    #[error(transparent)]
    Process(#[from] ProcessError),

    /// An HTTP client, TLS config or `http:` step failure.
    #[error(transparent)]
    Http(#[from] HttpError),

    /// A `mirroir-run import maestro` failure — a flow that cannot be read,
    /// or commands with no mirroir equivalent.
    #[error(transparent)]
    Maestro(#[from] MaestroError),

    /// A judge-scoring or drift-threshold failure.
    #[error(transparent)]
    Oracle(#[from] OracleError),

    /// A Playwright compile / invoke failure.
    #[error(transparent)]
    Playwright(#[from] PlaywrightError),

    /// A reporter document — Playwright's or mirroir-mcp's — that could not be
    /// ingested, or that recorded failures.
    #[error(transparent)]
    Report(#[from] ReportError),

    /// A `.mirroir/` pipeline failure — config discovery, archetype
    /// resolution, lockfile freshness, compose, or plan aggregation.
    #[error(transparent)]
    Mirroir(#[from] MirroirError),

    /// A `scene:` step that failed, ran out of budget, or went unreported.
    #[error(transparent)]
    Scene(#[from] SceneError),
}

/// `err` followed by each cause in its source chain, joined with `: ` — the
/// text form of an error for a sink that stores a string (the run summary
/// JSON, an aggregate's first failure). A log line records the error itself,
/// which renders the chain as `error.sources=[…]`.
#[must_use]
pub fn chain(err: &(dyn StdError + 'static)) -> String {
    let mut text = err.to_string();
    let mut cause = err.source();
    while let Some(inner) = cause {
        text.push_str(": ");
        text.push_str(&inner.to_string());
        cause = inner.source();
    }
    text
}

#[cfg(test)]
mod tests {
    use std::io;

    use super::{RunnerError, chain};

    /// The string form carries every cause, not only the outer message: a
    /// YAML typo names its line, an I/O failure its OS reason.
    #[test]
    fn chain_renders_every_cause() {
        let err = RunnerError::Io {
            context: "read scenario".to_owned(),
            source: io::Error::other("disk on fire"),
        };
        assert_eq!(chain(&err), "I/O error: read scenario: disk on fire");
    }
}
