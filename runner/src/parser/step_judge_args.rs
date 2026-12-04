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
// ABOUTME: `judge:` step arguments — the LLM oracle's profile, gate, and response source — checked
// ABOUTME: across fields at parse time, so a gate that cannot fail or two text sources never load.

use std::result::Result as StdResult;

use serde::Deserialize;
use thiserror::Error;

use crate::parser::drift_thresholds::UnitRatio;

/// Arguments for `judge` — LLM oracle step. Captured at scenario time; evaluated by the Rust post-hook.
#[derive(Debug, Clone, Deserialize, PartialEq)]
#[serde(try_from = "JudgeArgsRaw")]
pub struct JudgeArgs {
    /// Judge profile name (resolves against `oracles/profiles.yaml`).
    pub profile: String,
    /// SHA-256 of the user-prompt template; pinned for reproducibility.
    pub user_prompt_template_hash: String,
    /// CSS selector that locates the response text in the captured DOM.
    pub response_selector: String,
    /// Minimum score for PASS, before tolerance.
    pub pass_threshold: UnitRatio,
    /// Tolerance band around `pass_threshold` to absorb hosted-model
    /// stochasticity. Always below `pass_threshold`, so some score fails.
    pub pass_threshold_tolerance: Option<UnitRatio>,
    /// Human-readable signal (not load-bearing — for log readability).
    pub expected_signal: Option<String>,
    /// Optional drift-detection configuration over the response text.
    pub response_drift: Option<ResponseDriftConfig>,
    /// Where the judged text comes from when the page does not supply it:
    /// `response_text:` inline, or `response_file:` on disk. A scenario names
    /// at most one.
    pub response: Option<JudgeResponse>,
    /// Path to the text this step drifts from, in place of the
    /// `.harness/last-green.json` entry. Read on an ordinary run; rewritten
    /// with what the run judged under `mirroir-run accept`.
    pub drift_baseline_file: Option<String>,
}

/// The judged text a `judge:` step names itself, instead of reading it from
/// the page through `mirroir-captures`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum JudgeResponse {
    /// `response_text:` — the text inline, e.g. captured by an `http:` probe.
    Text(String),
    /// `response_file:` — a file a preceding step wrote: a `cross_surface:`
    /// capture's `to`, or a producer outside this run.
    File(String),
}

/// Why a `judge:` step was refused at parse time.
#[derive(Debug, Clone, Copy, PartialEq, Error)]
pub enum JudgeArgsError {
    /// Both `response_text:` and `response_file:` were given.
    #[error("`response_text` and `response_file` are mutually exclusive; name one source")]
    TwoResponseSources,
    /// The tolerance reaches the threshold, so every score would pass.
    #[error(
        "`pass_threshold_tolerance` {tolerance} is not below `pass_threshold` {threshold}: every score would pass"
    )]
    ToleranceSwallowsThreshold {
        /// The declared tolerance.
        tolerance: f64,
        /// The declared threshold.
        threshold: f64,
    },
}

/// `judge:` as a scenario writes it, before the cross-field checks.
#[derive(Deserialize)]
struct JudgeArgsRaw {
    profile: String,
    user_prompt_template_hash: String,
    response_selector: String,
    pass_threshold: UnitRatio,
    #[serde(default)]
    pass_threshold_tolerance: Option<UnitRatio>,
    #[serde(default)]
    expected_signal: Option<String>,
    #[serde(default)]
    response_drift: Option<ResponseDriftConfig>,
    #[serde(default)]
    response_text: Option<String>,
    #[serde(default)]
    response_file: Option<String>,
    #[serde(default)]
    drift_baseline_file: Option<String>,
}

impl TryFrom<JudgeArgsRaw> for JudgeArgs {
    type Error = JudgeArgsError;

    fn try_from(raw: JudgeArgsRaw) -> StdResult<Self, Self::Error> {
        let response = match (raw.response_text, raw.response_file) {
            (Some(_), Some(_)) => return Err(JudgeArgsError::TwoResponseSources),
            (Some(text), None) => Some(JudgeResponse::Text(text)),
            (None, Some(path)) => Some(JudgeResponse::File(path)),
            (None, None) => None,
        };
        if let Some(tolerance) = raw.pass_threshold_tolerance
            && tolerance >= raw.pass_threshold
        {
            return Err(JudgeArgsError::ToleranceSwallowsThreshold {
                tolerance: tolerance.get(),
                threshold: raw.pass_threshold.get(),
            });
        }
        Ok(Self {
            profile: raw.profile,
            user_prompt_template_hash: raw.user_prompt_template_hash,
            response_selector: raw.response_selector,
            pass_threshold: raw.pass_threshold,
            pass_threshold_tolerance: raw.pass_threshold_tolerance,
            expected_signal: raw.expected_signal,
            response_drift: raw.response_drift,
            response,
            drift_baseline_file: raw.drift_baseline_file,
        })
    }
}

/// Configuration for response-text drift detection between runs.
#[derive(Debug, Clone, Copy, Deserialize, PartialEq)]
pub struct ResponseDriftConfig {
    /// Maximum normalized Levenshtein distance, in `[0, 1]`, from the
    /// previous-green response. Above it is DRIFT.
    pub max_levenshtein_pct: UnitRatio,
}

#[cfg(test)]
mod tests {
    use std::error::Error as StdError;
    use std::result::Result as StdResult;

    use serde_norway::Deserializer;
    use serde_norway::with::singleton_map_recursive;

    use super::{JudgeResponse, UnitRatio};
    use crate::parser::step::SkillStep;

    type TestResult = StdResult<(), Box<dyn StdError>>;

    fn parse(yaml: &str) -> StdResult<SkillStep, serde_norway::Error> {
        singleton_map_recursive::deserialize(Deserializer::from_str(yaml))
    }

    fn fail<T>(reason: String) -> StdResult<T, Box<dyn StdError>> {
        Err(reason.into())
    }

    #[test]
    fn judge_full_shape() -> TestResult {
        let yaml = r#"
judge:
  profile: fast-ci
  user_prompt_template_hash: "sha256:abc"
  response_selector: "[data-test=message-agent]"
  pass_threshold: 0.9
  pass_threshold_tolerance: 0.05
  response_drift:
    max_levenshtein_pct: 0.2
"#;
        let SkillStep::Judge(args) = parse(yaml)? else {
            return fail("expected Judge variant".to_owned());
        };
        assert_eq!(args.profile, "fast-ci");
        assert!((args.pass_threshold.get() - 0.9).abs() < f64::EPSILON);
        assert_eq!(
            args.pass_threshold_tolerance.map(UnitRatio::get),
            Some(0.05)
        );
        assert!(args.response_drift.is_some());
        Ok(())
    }

    /// Mutually exclusive sources and a tolerance that swallows the threshold
    /// are refused when the scenario parses, not resolved by silent precedence.
    #[test]
    fn judge_cross_field_mistakes_are_refused_at_parse_time() -> TestResult {
        let base = "judge:\n  profile: p\n  user_prompt_template_hash: h\n  response_selector: s\n";
        let both = format!("{base}  pass_threshold: 0.8\n  response_text: t\n  response_file: f\n");
        let Err(err) = parse(&both) else {
            return fail("both response sources must be refused".to_owned());
        };
        assert!(err.to_string().contains("mutually exclusive"), "{err}");

        let swallowed = format!("{base}  pass_threshold: 0.5\n  pass_threshold_tolerance: 0.5\n");
        let Err(err) = parse(&swallowed) else {
            return fail("a tolerance equal to the threshold must be refused".to_owned());
        };
        assert!(err.to_string().contains("every score would pass"), "{err}");

        let out_of_range = format!("{base}  pass_threshold: 80\n");
        if parse(&out_of_range).is_ok() {
            return fail("a pass_threshold of 80 must be refused".to_owned());
        }

        let file = format!("{base}  pass_threshold: 0.8\n  response_file: out.txt\n");
        let SkillStep::Judge(args) = parse(&file)? else {
            return fail("expected Judge variant".to_owned());
        };
        assert_eq!(
            args.response,
            Some(JudgeResponse::File("out.txt".to_owned()))
        );
        Ok(())
    }
}
