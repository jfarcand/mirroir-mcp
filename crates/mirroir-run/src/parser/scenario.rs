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
// ABOUTME: Scenario top-level YAML structure — the document type emitted by mirroir's recorder.
// ABOUTME: Wraps a version-gated list of SkillStep entries plus optional name/description/tags.

use std::fs;
use std::path::Path;

use serde::Deserialize;
use serde_norway::Value;

use crate::error::{Result, RunnerError};
use crate::parser::drift_thresholds::DriftThresholds;
use crate::parser::env::Environment;
use crate::parser::step::SkillStep;
use crate::parser::substitute::substitute_value;
use crate::parser::version::{self, ArtifactKind, SchemaVersion};

/// Top-level shape of a scenario YAML file.
///
/// Mirrors the `name / app / description / tags / steps` keys mirroir emits, plus the
/// runner-only `requires_clean_boot` (an older runner refuses it as unknown) and
/// `version` the runner gates on. Unknown keys are refused at a known minor and
/// ignored at a newer one — [`crate::parser::version`] decides which.
#[derive(Debug, Clone, Deserialize, PartialEq)]
pub struct Scenario {
    /// Schema version, gated by [`crate::parser::version::ArtifactKind::Scenario`].
    pub version: SchemaVersion,
    /// Human-readable scenario title.
    pub name: String,
    /// Optional app identifier — typically references an `APP.md` filename slug.
    #[serde(default)]
    pub app: Option<String>,
    /// Optional multi-line description.
    #[serde(default)]
    pub description: Option<String>,
    /// Optional tag list used for filtering and reporting.
    #[serde(default)]
    pub tags: Vec<String>,
    /// Optional `drift:` block — the most specific layer of the drift
    /// threshold hierarchy, above the sample's `APP.md` `drift_defaults:` and
    /// the `drift-defaults.yaml` on the search path.
    #[serde(default)]
    pub drift: Option<DriftThresholds>,
    /// In a `boot_once` sample, run this scenario against a server booted for
    /// it alone, then boot a fresh shared one for the scenarios after it: a
    /// destructive flow or a state reset neither inherits nor leaks state.
    /// Outside a `boot_once` sample every scenario already boots its own.
    #[serde(default)]
    pub requires_clean_boot: bool,
    /// Ordered list of steps the runner executes.
    #[serde(with = "serde_norway::with::singleton_map_recursive")]
    pub steps: Vec<SkillStep>,
}

/// Read, parse, `${VAR}`-substitute, and type a scenario YAML file, gating on
/// its `version`.
///
/// `extras` is layered on top of the process environment — `--sample` mode
/// uses it to expose `${MIRROIR_SAMPLE_DIR}` without touching the global
/// process env (which would require `unsafe`). Substitution runs on the
/// parsed document's string leaves, so a value carrying `:`, quotes or a
/// newline never changes the YAML's structure. A name some `spawn:` step
/// binds with `capture_stdout:` is left as written: the run produces its
/// value, and the steps after that spawn expand it at dispatch.
///
/// # Errors
///
/// * [`RunnerError::Io`] when the file can't be read.
/// * [`RunnerError::YamlParse`] when the YAML is malformed or doesn't fit the schema.
/// * [`RunnerError::UnsupportedVersion`] when the `version:` major is unsupported.
/// * [`RunnerError::UnknownFields`] for keys the scenario schema does not define.
pub fn load_scenario_with_extras(path: &Path, extras: &[(&str, String)]) -> Result<Scenario> {
    let raw = fs::read_to_string(path).map_err(|source| RunnerError::Io {
        context: format!("read scenario file {}", path.display()),
        source,
    })?;
    let file = path.display().to_string();
    let on_parse = |source| RunnerError::YamlParse {
        file: file.clone(),
        source,
    };
    let mut document: Value = serde_norway::from_str(&raw).map_err(on_parse)?;
    let mut env = Environment::from_process();
    for (name, value) in extras {
        env.set(*name, value.clone());
    }
    env.defer(captured_names(&document));
    substitute_value(&mut document, &env);
    version::from_yaml_value(ArtifactKind::Scenario, &file, document, on_parse)
}

/// [`load_scenario_with_extras`] with no extras — the `--validate`,
/// `--run-scenario` and `--emit` modes.
///
/// # Errors
///
/// Same as [`load_scenario_with_extras`].
pub fn load_scenario(path: &Path) -> Result<Scenario> {
    load_scenario_with_extras(path, &[])
}

/// The variable names the document's `spawn:` steps bind with `capture_stdout:`.
/// Load-time substitution leaves their placeholders for dispatch to expand.
#[must_use]
pub fn captured_names(document: &Value) -> Vec<String> {
    let Some(Value::Sequence(steps)) = document.get("steps") else {
        return Vec::new();
    };
    steps
        .iter()
        .filter_map(|step| step.get("spawn")?.get("capture_stdout")?.as_str())
        .map(str::to_owned)
        .collect()
}

#[cfg(test)]
mod tests {
    use std::error::Error as StdError;
    use std::result::Result as StdResult;

    use super::*;
    use crate::parser::drift_thresholds::DriftMetric;
    use crate::parser::step::SkillStep;
    use crate::parser::version::ArtifactKind;

    type TestResult = StdResult<(), Box<dyn StdError>>;

    fn fail<T>(reason: String) -> StdResult<T, Box<dyn StdError>> {
        Err(reason.into())
    }

    #[test]
    fn parses_minimal_scenario() -> TestResult {
        let yaml = r#"
version: 1
name: smoke
steps:
  - launch: "App"
"#;
        let scenario: Scenario = serde_norway::from_str(yaml)?;
        assert_eq!(scenario.version, ArtifactKind::Scenario.current());
        assert_eq!(scenario.name, "smoke");
        assert_eq!(scenario.steps.len(), 1);
        let SkillStep::Launch(app) = &scenario.steps[0] else {
            return fail("expected Launch as first step".to_owned());
        };
        assert_eq!(app, "App");
        Ok(())
    }

    /// The scenario layer of the drift hierarchy parses, and a scenario that
    /// declares nothing leaves the layer empty rather than inventing values.
    #[test]
    fn parses_the_scenario_drift_block() -> TestResult {
        let yaml = r"
version: 1
name: drifty
drift:
  fingerprint_similarity: { min: 0.9 }
  response_levenshtein_pct: { max: 0.1 }
steps:
  - report: pass
";
        let scenario: Scenario = serde_norway::from_str(yaml)?;
        let thresholds = scenario.drift.ok_or("drift block was dropped")?;
        assert_eq!(
            thresholds.get(DriftMetric::FingerprintSimilarity),
            Some(0.9)
        );
        assert_eq!(thresholds.get(DriftMetric::JudgeScoreSwing), None);

        let bare: Scenario =
            serde_norway::from_str("version: 1\nname: plain\nsteps:\n  - report: pass\n")?;
        assert!(bare.drift.is_none());
        Ok(())
    }

    #[test]
    fn parses_full_scenario_with_optional_fields() -> TestResult {
        let yaml = r#"
version: 1
name: streaming smoke
app: spring-boot-ai-chat
description: |
  Boot, drive UI, judge reply.
tags: ["smoke", "streaming"]
steps:
  - target: { kind: web, browsers: [chrome], url: "http://localhost:8081/" }
  - wait_for: "Connected"
  - tap: "prompt-input"
  - type: "hello"
  - tap: "send"
"#;
        let scenario: Scenario = serde_norway::from_str(yaml)?;
        assert_eq!(scenario.app.as_deref(), Some("spring-boot-ai-chat"));
        assert_eq!(
            scenario.tags,
            vec!["smoke".to_owned(), "streaming".to_owned()]
        );
        assert_eq!(scenario.steps.len(), 5);
        Ok(())
    }
}
