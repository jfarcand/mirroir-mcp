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
// ABOUTME: Oracle / verdict step argument types — judge, drift, http, report, cross_surface.
// ABOUTME: The steps that judge, compare, call HTTP, report or capture across surfaces parse into these.

use std::collections::HashMap;
use std::fmt;
use std::result::Result as StdResult;
use std::time::Duration;

use crate::parser::drift_thresholds::UnitRatio;
use crate::parser::env::expand_bound;
use crate::parser::shorthand::ShorthandOr;
use crate::parser::step::TargetKind;
use serde::Deserialize;
use thiserror::Error;

/// Arguments for `http` — REST probe with optional response assertions.
#[derive(Debug, Clone, Deserialize, PartialEq, Eq)]
pub struct HttpArgs {
    /// HTTP method.
    pub method: HttpMethod,
    /// Target URL.
    pub url: String,
    /// Optional required status code (e.g. `200`).
    #[serde(default)]
    pub expect_status: Option<u16>,
    /// Optional substrings the response body must contain.
    #[serde(default)]
    pub expect_body_contains: Vec<String>,
    /// Optional request timeout in seconds (defaults to 30 s when omitted).
    #[serde(default)]
    pub timeout_s: Option<u32>,
}

impl HttpArgs {
    /// The step with every variable `bound` holds expanded in its URL and
    /// expected body substrings.
    #[must_use]
    pub fn with_captures(&self, bound: &HashMap<String, String>) -> Self {
        Self {
            url: expand_bound(&self.url, bound),
            expect_body_contains: self
                .expect_body_contains
                .iter()
                .map(|needle| expand_bound(needle, bound))
                .collect(),
            ..self.clone()
        }
    }
}

/// HTTP method for the `http` step.
#[derive(Debug, Clone, Copy, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "UPPERCASE")]
pub enum HttpMethod {
    /// `GET`.
    Get,
    /// `POST`.
    Post,
    /// `PUT`.
    Put,
    /// `DELETE`.
    Delete,
    /// `HEAD`.
    Head,
    /// `PATCH`.
    Patch,
}

/// Arguments for `report` — emit a final verdict for the scenario.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReportArgs {
    /// Verdict to emit.
    pub verdict: ReportVerdict,
}

/// Scenario verdicts producible by an explicit `report` step.
#[derive(Debug, Clone, Copy, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum ReportVerdict {
    /// Scenario passed.
    Pass,
    /// Scenario failed.
    Fail,
    /// Scenario passed structurally but drifted from baseline.
    Drift,
    /// Cross-surface invariant verified.
    CrossSurfacePass,
}

/// Arguments for `cross_surface` — verify pairwise equivalence of N captured
/// responses (one per surface). Each entry is a path to a file a surface
/// wrote, so a web block's scrape, an iOS block's final screen, or a committed
/// file can all feed into the same equivalence check.
///
/// Unknown keys are refused: a misspelt `captures:` would otherwise leave the
/// step comparing whatever stale files sit at the listed paths.
#[derive(Debug, Clone, Deserialize, PartialEq)]
pub struct CrossSurfaceArgs {
    /// Filesystem paths whose contents are compared pairwise.
    pub response_files: Vec<String>,
    /// Minimum pairwise fingerprint similarity in `[0, 1]`. Required: the
    /// threshold *is* the gate, so the scenario declares how close the surfaces
    /// have to be rather than inheriting a number nobody chose.
    pub min_similarity: UnitRatio,
    /// Files this run writes before comparing, one per captured surface: a web
    /// block scrapes a selector, an iOS block records its final screen. Each
    /// produces one of the `response_files` instead of a hand-committed copy.
    #[serde(default)]
    pub captures: Vec<CrossSurfaceCapture>,
}

/// One surface's capture, written to `to` during replay.
#[derive(Debug, Clone, Deserialize, PartialEq, Eq)]
pub struct CrossSurfaceCapture {
    /// The block whose run produces the text.
    pub surface: CaptureSurface,
    /// For `surface: web`, the CSS / Playwright selector whose text is scraped.
    /// An iOS capture is the block's final screen and takes none.
    #[serde(default)]
    pub selector: Option<String>,
    /// File path the captured text is written to. Must be one of
    /// `response_files`. `${MIRROIR_SAMPLE_DIR}` is resolved at load time.
    pub to: String,
}

/// A surface this binary runs as a device block — the kinds of `target:` it
/// executes — and the surface a `cross_surface` capture reads.
#[derive(Debug, Clone, Copy, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum CaptureSurface {
    /// Scraped from the page by the scenario's Playwright invocation.
    Web,
    /// The final screen of the scenario's iOS block, read by mirroir-mcp's OCR.
    Ios,
}

impl CaptureSurface {
    /// The `target:` kind that opens this surface's block.
    #[must_use]
    pub const fn target_kind(self) -> TargetKind {
        match self {
            Self::Web => TargetKind::Web,
            Self::Ios => TargetKind::Ios,
        }
    }

    /// The surface as a scenario spells it.
    #[must_use]
    pub const fn as_yaml(self) -> &'static str {
        match self {
            Self::Web => "web",
            Self::Ios => "ios",
        }
    }
}

impl fmt::Display for CaptureSurface {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_yaml())
    }
}

impl<'de> Deserialize<'de> for ReportArgs {
    fn deserialize<D>(deserializer: D) -> StdResult<Self, D::Error>
    where
        D: serde::Deserializer<'de>,
    {
        #[derive(Deserialize)]
        struct Full {
            verdict: ReportVerdict,
        }
        Ok(
            match ShorthandOr::<ReportVerdict, Full>::deserialize(deserializer)? {
                ShorthandOr::Shorthand(v) => Self { verdict: v },
                ShorthandOr::Record(Full { verdict }) => Self { verdict },
            },
        )
    }
}

/// The shortest `measure:` ceiling: Playwright reads a timeout of 0 ms as
/// "no timeout", so anything that would round to it is refused.
const MIN_MEASURE_SECONDS: f64 = 0.001;

/// Why a `measure:` `max_seconds` was refused.
#[derive(Debug, Clone, Copy, PartialEq, Error)]
#[error("{value} is not a finite number of seconds of at least {MIN_MEASURE_SECONDS}")]
pub struct MeasureSecondsError {
    /// The refused value.
    pub value: f64,
}

/// A `measure:` step's `max_seconds`: finite and at least a millisecond. NaN,
/// infinity, zero and negative values do not deserialize.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Deserialize)]
#[serde(try_from = "f64")]
pub struct MeasureSeconds(Duration);

impl MeasureSeconds {
    /// The ceiling as a duration.
    #[must_use]
    pub const fn duration(self) -> Duration {
        self.0
    }

    /// The ceiling in seconds, for comparing with an observed latency.
    #[must_use]
    pub const fn seconds(self) -> f64 {
        self.0.as_secs_f64()
    }
}

impl TryFrom<f64> for MeasureSeconds {
    type Error = MeasureSecondsError;

    fn try_from(value: f64) -> StdResult<Self, Self::Error> {
        if value < MIN_MEASURE_SECONDS {
            return Err(MeasureSecondsError { value });
        }
        Duration::try_from_secs_f64(value)
            .map(Self)
            .map_err(|_| MeasureSecondsError { value })
    }
}

impl fmt::Display for MeasureSeconds {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.seconds())
    }
}

#[cfg(test)]
mod tests {
    use std::error::Error as StdError;
    use std::result::Result as StdResult;

    use serde_norway::Deserializer;
    use serde_norway::with::singleton_map_recursive;

    use super::{HttpMethod, MeasureSeconds, ReportArgs, ReportVerdict};
    use crate::parser::step::SkillStep;

    type TestResult = StdResult<(), Box<dyn StdError>>;

    fn parse(yaml: &str) -> StdResult<SkillStep, serde_norway::Error> {
        singleton_map_recursive::deserialize(Deserializer::from_str(yaml))
    }

    fn fail<T>(reason: String) -> StdResult<T, Box<dyn StdError>> {
        Err(reason.into())
    }

    #[test]
    fn http_get_with_assertions() -> TestResult {
        let yaml = r#"
http:
  method: GET
  url: "http://localhost:8081/api/transport-info"
  expect_status: 200
  expect_body_contains: ["webtransport", "websocket"]
"#;
        let SkillStep::Http(args) = parse(yaml)? else {
            return fail("expected Http variant".to_owned());
        };
        assert_eq!(args.method, HttpMethod::Get);
        assert_eq!(args.expect_status, Some(200));
        assert_eq!(
            args.expect_body_contains,
            vec!["webtransport".to_owned(), "websocket".to_owned()]
        );
        Ok(())
    }

    #[test]
    fn report_shorthand_and_full() -> TestResult {
        let short = parse("report: pass")?;
        let full = parse("report: { verdict: drift }")?;
        assert!(matches!(
            short,
            SkillStep::Report(ReportArgs {
                verdict: ReportVerdict::Pass
            })
        ));
        assert!(matches!(
            full,
            SkillStep::Report(ReportArgs {
                verdict: ReportVerdict::Drift
            })
        ));
        Ok(())
    }

    /// NaN, zero, negative and sub-millisecond ceilings would make the
    /// emitted wait unbounded; none of them deserialize.
    #[test]
    fn a_measure_ceiling_must_be_at_least_a_millisecond() {
        for refused in [f64::NAN, f64::INFINITY, 0.0, -1.0, 0.0001] {
            assert!(MeasureSeconds::try_from(refused).is_err(), "{refused}");
        }
        assert!(
            MeasureSeconds::try_from(2.5)
                .is_ok_and(|ceiling| ceiling.duration().as_millis() == 2500)
        );
    }
}
