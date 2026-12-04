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
// ABOUTME: Drift threshold data types — one layer of the hierarchy and the metrics it names.
// ABOUTME: Gate values are range-checked newtypes, so NaN or an out-of-range number never deserializes.

use std::fmt;
use std::result::Result as StdResult;
use std::str::FromStr;

use serde::Deserialize;
use thiserror::Error;

/// Why a gate value was refused. Surfaces as the cause of the YAML parse
/// error of the document that carried it.
#[derive(Debug, Clone, Copy, PartialEq, Error)]
pub enum RatioError {
    /// A value that must be a fraction in `[0, 1]` was outside it, or NaN.
    #[error("{value} is not a ratio in [0, 1]")]
    OutsideUnitRange {
        /// The refused value.
        value: f64,
    },
    /// A value that must be a finite, non-negative number was not.
    #[error("{value} is not a finite, non-negative number")]
    NotFiniteNonNegative {
        /// The refused value.
        value: f64,
    },
    /// Text that is not a number at all.
    #[error("not a number")]
    NotANumber,
}

/// A gate value in `[0, 1]`: a similarity floor, a distance ceiling, a judge
/// score. NaN and out-of-range input do not deserialize.
#[derive(Debug, Clone, Copy, PartialEq, PartialOrd, Deserialize)]
#[serde(try_from = "f64")]
pub struct UnitRatio(f64);

impl UnitRatio {
    /// The value, checked.
    ///
    /// # Errors
    ///
    /// [`RatioError::OutsideUnitRange`] for NaN or a value outside `[0, 1]`.
    pub fn new(value: f64) -> StdResult<Self, RatioError> {
        if (0.0..=1.0).contains(&value) {
            Ok(Self(value))
        } else {
            Err(RatioError::OutsideUnitRange { value })
        }
    }

    /// The ratio as a plain number.
    #[must_use]
    pub const fn get(self) -> f64 {
        self.0
    }
}

impl TryFrom<f64> for UnitRatio {
    type Error = RatioError;

    fn try_from(value: f64) -> StdResult<Self, Self::Error> {
        Self::new(value)
    }
}

impl FromStr for UnitRatio {
    type Err = RatioError;

    fn from_str(text: &str) -> StdResult<Self, Self::Err> {
        let value: f64 = text.trim().parse().map_err(|_| RatioError::NotANumber)?;
        Self::new(value)
    }
}

impl fmt::Display for UnitRatio {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.0)
    }
}

/// A relative increase: finite and non-negative, with no upper bound — a
/// latency may legitimately be allowed to double (`1.0`) or more.
#[derive(Debug, Clone, Copy, PartialEq, PartialOrd, Deserialize)]
#[serde(try_from = "f64")]
pub struct IncreaseRatio(f64);

impl IncreaseRatio {
    /// The value, checked.
    ///
    /// # Errors
    ///
    /// [`RatioError::NotFiniteNonNegative`] for NaN, infinity, or a negative value.
    pub fn new(value: f64) -> StdResult<Self, RatioError> {
        if value.is_finite() && value >= 0.0 {
            Ok(Self(value))
        } else {
            Err(RatioError::NotFiniteNonNegative { value })
        }
    }

    /// The increase as a plain number.
    #[must_use]
    pub const fn get(self) -> f64 {
        self.0
    }
}

impl TryFrom<f64> for IncreaseRatio {
    type Error = RatioError;

    fn try_from(value: f64) -> StdResult<Self, Self::Error> {
        Self::new(value)
    }
}

/// The drift metrics the runner compares against a last-green baseline.
///
/// Every metric is resolved through the same three-layer hierarchy and every
/// one of them is fail-closed: see
/// [`crate::oracle::thresholds::DriftPolicy::resolve`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DriftMetric {
    /// Jaccard similarity of the response's token-set fingerprint. A floor:
    /// an observation *below* the resolved value is drift.
    FingerprintSimilarity,
    /// Absolute change in the judge's score against the same baseline. A
    /// ceiling on `|current - baseline|`.
    JudgeScoreSwing,
    /// Normalized Levenshtein distance of the response text. A ceiling.
    ResponseLevenshteinPct,
    /// Fractional increase of a `measure:` latency over its baseline. A
    /// ceiling on `(current - baseline) / baseline`.
    StepLatencyPctIncrease,
    /// Fractional increase of a passing `scene:` step's total tokens over its
    /// last green run with the same model. A ceiling.
    SceneTokensPctIncrease,
    /// Fractional increase of the frames a passing `scene:` step took to see
    /// its success predicate, against the same model. A ceiling.
    SceneFramesPctIncrease,
}

impl DriftMetric {
    /// The metric's key, spelled exactly as the YAML layers spell it.
    #[must_use]
    pub const fn key(self) -> &'static str {
        match self {
            Self::FingerprintSimilarity => "fingerprint_similarity",
            Self::JudgeScoreSwing => "judge_score_swing",
            Self::ResponseLevenshteinPct => "response_levenshtein_pct",
            Self::StepLatencyPctIncrease => "step_latency_pct_increase",
            Self::SceneTokensPctIncrease => "scene_tokens_pct_increase",
            Self::SceneFramesPctIncrease => "scene_frames_pct_increase",
        }
    }

    /// Every metric, for exhaustive reporting and tests.
    #[must_use]
    pub const fn all() -> [Self; 6] {
        [
            Self::FingerprintSimilarity,
            Self::JudgeScoreSwing,
            Self::ResponseLevenshteinPct,
            Self::StepLatencyPctIncrease,
            Self::SceneTokensPctIncrease,
            Self::SceneFramesPctIncrease,
        ]
    }
}

impl fmt::Display for DriftMetric {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.key())
    }
}

/// A floor threshold — observations below `min` are drift.
#[derive(Debug, Clone, Copy, Deserialize, PartialEq)]
pub struct MinThreshold {
    /// Lowest acceptable observation.
    pub min: UnitRatio,
}

/// A ceiling on a `[0, 1]` distance — observations above `max` are drift.
#[derive(Debug, Clone, Copy, Deserialize, PartialEq)]
pub struct MaxRatioThreshold {
    /// Highest acceptable observation.
    pub max: UnitRatio,
}

/// A ceiling on a relative increase — observations above `max` are drift.
#[derive(Debug, Clone, Copy, Deserialize, PartialEq)]
pub struct MaxIncreaseThreshold {
    /// Highest acceptable increase over the baseline.
    pub max: IncreaseRatio,
}

/// A ceiling on absolute change — swings above `max_delta` are drift.
#[derive(Debug, Clone, Copy, Deserialize, PartialEq)]
pub struct MaxDeltaThreshold {
    /// Highest acceptable absolute change from the baseline.
    pub max_delta: UnitRatio,
}

/// One layer of the drift threshold hierarchy.
///
/// Every field is optional: a layer declares only the metrics it wants to own
/// and leaves the rest to the layer below it.
#[derive(Debug, Clone, Copy, Default, Deserialize, PartialEq)]
pub struct DriftThresholds {
    /// `fingerprint_similarity: { min: … }`.
    #[serde(default)]
    pub fingerprint_similarity: Option<MinThreshold>,
    /// `judge_score_swing: { max_delta: … }`.
    #[serde(default)]
    pub judge_score_swing: Option<MaxDeltaThreshold>,
    /// `response_levenshtein_pct: { max: … }`.
    #[serde(default)]
    pub response_levenshtein_pct: Option<MaxRatioThreshold>,
    /// `step_latency_pct_increase: { max: … }`.
    #[serde(default)]
    pub step_latency_pct_increase: Option<MaxIncreaseThreshold>,
    /// `scene_tokens_pct_increase: { max: … }`.
    #[serde(default)]
    pub scene_tokens_pct_increase: Option<MaxIncreaseThreshold>,
    /// `scene_frames_pct_increase: { max: … }`.
    #[serde(default)]
    pub scene_frames_pct_increase: Option<MaxIncreaseThreshold>,
}

impl DriftThresholds {
    /// This layer's value for `metric`, if it declares one.
    #[must_use]
    pub fn get(&self, metric: DriftMetric) -> Option<f64> {
        match metric {
            DriftMetric::FingerprintSimilarity => self.fingerprint_similarity.map(|t| t.min.get()),
            DriftMetric::JudgeScoreSwing => self.judge_score_swing.map(|t| t.max_delta.get()),
            DriftMetric::ResponseLevenshteinPct => {
                self.response_levenshtein_pct.map(|t| t.max.get())
            }
            DriftMetric::StepLatencyPctIncrease => {
                self.step_latency_pct_increase.map(|t| t.max.get())
            }
            DriftMetric::SceneTokensPctIncrease => {
                self.scene_tokens_pct_increase.map(|t| t.max.get())
            }
            DriftMetric::SceneFramesPctIncrease => {
                self.scene_frames_pct_increase.map(|t| t.max.get())
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use std::error::Error as StdError;
    use std::result::Result as StdResult;

    use super::{DriftMetric, DriftThresholds, IncreaseRatio, RatioError, UnitRatio};

    type TestResult = StdResult<(), Box<dyn StdError>>;

    #[test]
    fn a_unit_ratio_refuses_nan_and_values_outside_zero_to_one() {
        for value in [f64::NAN, -0.01, 1.01, 15.0, f64::INFINITY] {
            assert!(
                matches!(
                    UnitRatio::new(value),
                    Err(RatioError::OutsideUnitRange { .. })
                ),
                "{value} must be refused"
            );
        }
        for value in [0.0, 0.5, 1.0] {
            assert!(UnitRatio::new(value).is_ok(), "{value} must be accepted");
        }
    }

    #[test]
    fn an_increase_ratio_allows_more_than_one_but_not_negative_or_nan() {
        assert!(IncreaseRatio::new(2.5).is_ok());
        for value in [f64::NAN, -0.1, f64::INFINITY] {
            assert!(
                matches!(
                    IncreaseRatio::new(value),
                    Err(RatioError::NotFiniteNonNegative { .. })
                ),
                "{value} must be refused"
            );
        }
    }

    #[test]
    fn a_percent_written_as_a_whole_number_does_not_deserialize() -> TestResult {
        let refused =
            serde_norway::from_str::<DriftThresholds>("response_levenshtein_pct: { max: 20 }");
        let Err(err) = refused else {
            return Err("a ceiling of 20 on a [0, 1] distance must be refused".into());
        };
        if !err.to_string().contains("[0, 1]") {
            return Err(format!("the refusal does not name the range: {err}").into());
        }
        let nan =
            serde_norway::from_str::<DriftThresholds>("fingerprint_similarity: { min: .nan }");
        if nan.is_ok() {
            return Err("a NaN floor must be refused".into());
        }
        let layer: DriftThresholds =
            serde_norway::from_str("step_latency_pct_increase: { max: 1.5 }")?;
        assert_eq!(layer.get(DriftMetric::StepLatencyPctIncrease), Some(1.5));
        Ok(())
    }
}
