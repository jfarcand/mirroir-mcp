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
// ABOUTME: Structured error type for the oracle layer — judge scoring plus drift threshold resolution.
// ABOUTME: Converts into RunnerError via #[from]; every variant carries the fields its message needs.

use std::io;
use std::path::{Path, PathBuf};

use thiserror::Error;

use crate::parser::drift_thresholds::DriftMetric;

/// Errors raised by the LLM judge and the drift detector.
///
/// The oracle layer — profile registry, judge scoring, drift threshold
/// resolution, the last-green baseline store — owns this enum so
/// [`crate::error::RunnerError`] stays the runner-wide surface. Every variant
/// converts into [`crate::error::RunnerError::Oracle`] through `#[from]`, so
/// `?` propagates them unchanged.
#[derive(Debug, Error)]
pub enum OracleError {
    /// Scenario named a judge profile the registry doesn't know.
    #[error("unknown judge profile `{profile}`")]
    UnknownProfile {
        /// Name of the missing profile.
        profile: String,
    },

    /// The judge profile required an environment variable for its API key.
    #[error("judge profile `{profile}` requires env `{env_var}` to be set")]
    MissingApiKey {
        /// The profile that requires the key.
        profile: String,
        /// Name of the environment variable that wasn't found.
        env_var: String,
    },

    /// HTTP transport to the LLM provider failed.
    #[error("judge HTTP transport to `{url}` failed")]
    Transport {
        /// Provider URL that was being contacted.
        url: String,
        /// Underlying `reqwest` error.
        #[source]
        source: reqwest::Error,
    },

    /// The provider answered with a non-success HTTP status.
    #[error("judge provider `{url}` answered HTTP {status}: {body}")]
    ProviderStatus {
        /// Provider URL that was contacted.
        url: String,
        /// The HTTP status code.
        status: u16,
        /// The response body, as the provider sent it.
        body: String,
    },

    /// The provider answered with a body that is not JSON.
    #[error("judge provider `{url}` sent a body that is not JSON")]
    ReplyNotJson {
        /// Provider URL that was contacted.
        url: String,
        /// Underlying JSON error.
        #[source]
        source: serde_json::Error,
    },

    /// A judge step found no response to score: no `response_text`, no
    /// `response_file`, and no page capture under its index.
    #[error(
        "no response source for judge step {index}: set response_text or response_file, or place the step after a web block so `{selector}` is captured"
    )]
    NoResponseSource {
        /// The judge step's index.
        index: usize,
        /// The selector the step's page capture would have read.
        selector: String,
    },

    /// The provider responded but the shape was unexpected.
    #[error("judge response decode failed: {reason}")]
    Decode {
        /// Short human-readable description of what was wrong.
        reason: String,
    },

    /// A judge profiles file, or a system prompt one names, exists but could
    /// not be read.
    #[error("failed to read judge profiles input {}", path.display())]
    ProfilesRead {
        /// Path to the unreadable file.
        path: PathBuf,
        /// Underlying I/O failure.
        #[source]
        source: io::Error,
    },

    /// `oracles/profiles.yaml` is not a `profiles:` list of judge profiles.
    #[error("failed to parse judge profiles from {}", path.display())]
    ProfilesParse {
        /// Path to the offending `profiles.yaml`.
        path: PathBuf,
        /// Underlying YAML error.
        #[source]
        source: serde_norway::Error,
    },

    /// A judge profile declares only one of `system_prompt` and
    /// `system_prompt_sha256`; the prompt is pinned by both or neither.
    #[error(
        "profile `{profile}` in {} must declare system_prompt and system_prompt_sha256 together",
        path.display()
    )]
    SystemPromptUnpinned {
        /// The profile's name.
        profile: String,
        /// Path to the `profiles.yaml` declaring it.
        path: PathBuf,
    },

    /// Scenario pinned a `user_prompt_template_hash` that no longer matches the
    /// current oracle prompt template — the prompt changed, so the scenario's
    /// score calibration is stale and must be re-pinned.
    #[error(
        "judge user_prompt_template_hash mismatch: scenario pinned `{declared}` but current template is `{expected}` — re-pin the scenario"
    )]
    TemplateMismatch {
        /// Hash of the current oracle user-prompt template.
        expected: String,
        /// Hash the scenario declared.
        declared: String,
    },

    /// A judge profile's system prompt does not hash to its pin.
    #[error(
        "judge profile `{profile}`: system prompt {source_name} is `{actual}`, pinned `{pinned}` — update the pin with the prompt"
    )]
    SystemPromptMismatch {
        /// Profile name.
        profile: String,
        /// Where the prompt came from.
        source_name: String,
        /// The pin the profile declares.
        pinned: String,
        /// The digest of the text that was read.
        actual: String,
    },

    /// Judge scored the response below `pass_threshold - tolerance`.
    #[error("judge score {score:.3} below pass_threshold {threshold:.3} (profile `{profile}`)")]
    BelowThreshold {
        /// Profile that ran the scoring.
        profile: String,
        /// Score the judge returned.
        score: f64,
        /// Effective pass threshold (after tolerance subtracted).
        threshold: f64,
    },

    /// A drift metric had to be evaluated and no layer of the threshold
    /// hierarchy declared a value for it. Fail-closed: the runner refuses to
    /// invent a ceiling, because a guessed threshold silently decides whether
    /// a semantic change is a DRIFT verdict or a green run.
    #[error(
        "unspecified drift threshold for {metric} — declare it in the scenario's `drift:` block, the sample's APP.md `drift_defaults:`, or a `drift-defaults.yaml` on the search path"
    )]
    ThresholdUnspecified {
        /// The metric whose threshold could not be resolved.
        metric: DriftMetric,
    },

    /// No `drift-defaults.yaml` exists at any candidate on the search path.
    /// The global layer is required to exist (fail-closed): without it, every
    /// metric a scenario and its APP.md leave undeclared has no threshold, and
    /// the run would only discover that once a comparison is already due.
    #[error(
        "no drift-defaults.yaml found (searched: {}); the global layer is required (fail-closed)",
        display_paths(.searched)
    )]
    ThresholdsMissing {
        /// Every candidate path the loader checked, most specific first.
        searched: Vec<PathBuf>,
    },

    /// A `drift-defaults.yaml` or an APP.md holding a `drift_defaults:` block
    /// exists but could not be read.
    #[error("failed to read drift thresholds from {}", path.display())]
    ThresholdsRead {
        /// Path to the offending file.
        path: PathBuf,
        /// Underlying I/O failure.
        #[source]
        source: io::Error,
    },

    /// A `drift-defaults.yaml` or an APP.md `drift_defaults:` block is not a
    /// threshold document.
    #[error("failed to parse drift thresholds from {}", path.display())]
    ThresholdsParse {
        /// Path to the offending file.
        path: PathBuf,
        /// Underlying YAML error.
        #[source]
        source: serde_norway::Error,
    },

    /// The last-green baseline store exists but could not be read.
    #[error("failed to read the last-green baseline at {}", path.display())]
    BaselineRead {
        /// Path to the offending `last-green.json`.
        path: PathBuf,
        /// Underlying I/O failure.
        #[source]
        source: io::Error,
    },

    /// The last-green baseline store is not a baseline document.
    #[error("failed to parse the last-green baseline at {}", path.display())]
    BaselineParse {
        /// Path to the offending `last-green.json`.
        path: PathBuf,
        /// Underlying JSON error.
        #[source]
        source: serde_json::Error,
    },

    /// `mirroir-mcp test` passed an `ios` block it was asked to record, and
    /// left no compiled skill where it was told to write one. The next run
    /// would have no screen reference to compare against, so the run fails
    /// now instead of passing without one.
    #[error(
        "mirroir-mcp passed the ios block but recorded no compiled screen reference at {staged}; nothing was written to {destination}"
    )]
    CompiledNotRecorded {
        /// Where `mirroir-mcp test --compiled-out` was told to write.
        staged: PathBuf,
        /// The reference the run would have recorded.
        destination: PathBuf,
    },
}

/// Render a list of paths as one comma-separated string for an error message.
fn display_paths(paths: &[PathBuf]) -> String {
    paths
        .iter()
        .map(PathBuf::as_path)
        .map(Path::display)
        .map(|path| path.to_string())
        .collect::<Vec<_>>()
        .join(", ")
}
