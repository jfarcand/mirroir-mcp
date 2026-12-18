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
// ABOUTME: SAMPLE.md parser — extracts the first fenced ```yaml block from a markdown file.
// ABOUTME: Yields SampleManifest with session.boot + session.scenarios.{must_pass,nice_to_pass}.

use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::ops::Range;
use std::path::{Path, PathBuf};
use std::result::Result as StdResult;

use serde::{Deserialize, Serialize, Serializer};
use serde_norway::Value;

use crate::error::{Result, RunnerError};
use crate::parser::env::Environment;
use crate::parser::substitute::substitute_value;
use crate::parser::version::{self, ArtifactKind, SchemaVersion};

/// Top-level shape of a `SAMPLE.md` manifest (the fenced YAML block inside it).
///
/// A `SAMPLE.md` is a markdown file colocated with an Atmosphere sample. The
/// runner extracts the first fenced `yaml` code block and deserializes it
/// into this struct. The rest of the markdown is prose for human readers and
/// is ignored at parse time.
#[derive(Debug, Clone, Deserialize, Serialize, PartialEq, Eq)]
pub struct SampleManifest {
    /// Schema version, gated by [`crate::parser::version::ArtifactKind::Sample`].
    pub version: SchemaVersion,
    /// Session block — how the runner boots the sample and which scenarios to drive.
    pub session: Session,
    /// Optional human-readable name.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    /// Optional multi-line description.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
}

/// `session:` block inside a [`SampleManifest`].
#[derive(Debug, Clone, Deserialize, Serialize, PartialEq, Eq)]
pub struct Session {
    /// How to boot the sample's process. Used to fill `spawn:` step defaults
    /// when a scenario writes `from: SAMPLE.md`.
    pub boot: Boot,
    /// Which scenario YAML files belong to which result tier.
    pub scenarios: Scenarios,
    /// When true, the runner boots the sample's process **once** before any
    /// scenarios run and kills it after the last scenario. Scenarios still
    /// declare `spawn: { from: SAMPLE.md }` for portability, but the runner
    /// observes the id already in flight and treats those spawns as no-ops.
    /// Default `false` (legacy per-scenario boot).
    #[serde(default)]
    pub boot_once: bool,
    /// Optional TCP port for the runner to wait on after the shared boot.
    /// Only consulted when `boot_once` is true. When unset, the runner
    /// skips the wait — caller scenarios may issue their own `wait_port:`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub boot_ready_port: Option<u16>,
    /// Timeout in seconds for the boot-ready wait. Defaults to
    /// [`DEFAULT_BOOT_READY_TIMEOUT_S`] when `boot_ready_port` is set;
    /// ignored otherwise.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub boot_ready_timeout_s: Option<u32>,
}

/// `session.boot:` — the canonical command to start the sample under test.
#[derive(Debug, Clone, Deserialize, Serialize, PartialEq, Eq)]
pub struct Boot {
    /// Shell-words-tokenized command line (e.g. `"java -jar target/foo.jar"`).
    pub command: String,
    /// Working directory relative to the sample dir (`SAMPLE.md`'s parent).
    /// `None` accepts the current directory of the `mirroir-run` invocation.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
    /// Environment variable overrides for the boot process.
    #[serde(
        default,
        skip_serializing_if = "HashMap::is_empty",
        serialize_with = "sorted_by_key"
    )]
    pub env: HashMap<String, String>,
}

/// Seconds the shared boot may take to open `boot_ready_port` when the
/// manifest names a port and no `boot_ready_timeout_s`.
pub const DEFAULT_BOOT_READY_TIMEOUT_S: u32 = 60;

/// Serialize a map in key order, so a written `SAMPLE.md` is the same bytes
/// for the same entry on every run.
fn sorted_by_key<S: Serializer>(
    map: &HashMap<String, String>,
    serializer: S,
) -> StdResult<S::Ok, S::Error> {
    map.iter().collect::<BTreeMap<_, _>>().serialize(serializer)
}

/// `session.scenarios:` — scenario YAML files grouped by result tier.
#[derive(Debug, Clone, Deserialize, Serialize, PartialEq, Eq)]
pub struct Scenarios {
    /// Scenarios that must pass for the sample to be considered green.
    /// Paths are relative to the sample dir.
    #[serde(default)]
    pub must_pass: Vec<PathBuf>,
    /// Scenarios that are informational — FAIL doesn't fail the sample.
    /// Paths are relative to the sample dir.
    #[serde(default)]
    pub nice_to_pass: Vec<PathBuf>,
}

/// The byte range of the body of the first fenced `yaml` (or `yml`) code
/// block of a markdown document: from the line after the opening fence to
/// the start of the closing fence's line.
///
/// Fences are matched line by line, ignoring leading whitespace, so an
/// indented fence or a CRLF document is found. Fences that lack the explicit
/// `yaml` / `yml` tag are ignored — `SAMPLE.md` must use a tagged fence so
/// prose code samples don't get parsed as the manifest.
#[must_use]
pub fn fenced_yaml_span(markdown: &str) -> Option<Range<usize>> {
    let mut offset = 0;
    let mut body_start = None;
    for line in markdown.split_inclusive('\n') {
        let trimmed = line.trim_start();
        if let Some(start) = body_start {
            if trimmed.starts_with("```") {
                return Some(start..offset);
            }
        } else if trimmed.starts_with("```yaml") || trimmed.starts_with("```yml") {
            body_start = Some(offset + line.len());
        }
        offset += line.len();
    }
    None
}

/// The body of the first fenced `yaml` (or `yml`) code block of a markdown
/// document, located by [`fenced_yaml_span`]. `None` if no such block exists.
#[must_use]
pub fn extract_yaml_block(markdown: &str) -> Option<String> {
    fenced_yaml_span(markdown).map(|span| markdown[span].to_owned())
}

/// The YAML front matter of a markdown document: the lines between a `---`
/// that opens the document (its first non-blank line) and the next `---`
/// line. `None` when the document does not open with `---` or the block is
/// never closed. A `---` rule further down is a markdown rule, not front matter.
#[must_use]
pub fn front_matter_block(markdown: &str) -> Option<String> {
    let mut lines = markdown
        .split_inclusive('\n')
        .skip_while(|line| line.trim().is_empty());
    if lines.next()?.trim() != "---" {
        return None;
    }
    let mut body = String::new();
    for line in lines {
        if line.trim() == "---" {
            return Some(body);
        }
        body.push_str(line);
    }
    None
}

/// Read, `${VAR}`-substitute, and type a `SAMPLE.md` manifest, gating on its
/// `version` field.
///
/// `extras` is layered on top of the process environment, as in
/// [`crate::parser::scenario::load_scenario_with_extras`]. Substitution runs on
/// the string leaves of the parsed fenced yaml block only — markdown prose
/// around it is left untouched. This lets a SAMPLE.md declare
/// `cwd: "${ATMOSPHERE_HOME}"` and resolve it from the caller's environment at
/// load time.
///
/// # Errors
///
/// * [`RunnerError::Io`] when the file can't be read.
/// * [`RunnerError::SampleMissingYaml`] when no fenced yaml block is present.
/// * [`RunnerError::YamlParse`] when the YAML body is malformed or doesn't fit the schema.
/// * [`RunnerError::UnsupportedVersion`] when the manifest's `version:` major is unsupported.
/// * [`RunnerError::UnknownFields`] for keys the manifest schema does not define.
pub fn load_sample_manifest_with_extras(
    path: &Path,
    extras: &[(&str, String)],
) -> Result<SampleManifest> {
    let raw = fs::read_to_string(path).map_err(|source| RunnerError::Io {
        context: format!("read SAMPLE.md at {}", path.display()),
        source,
    })?;
    let body = extract_yaml_block(&raw).ok_or_else(|| RunnerError::SampleMissingYaml {
        path: path.display().to_string(),
    })?;
    let file = path.display().to_string();
    let on_parse = |source| RunnerError::YamlParse {
        file: file.clone(),
        source,
    };
    let mut document: Value = serde_norway::from_str(&body).map_err(on_parse)?;
    let mut env = Environment::from_process();
    for (name, value) in extras {
        env.set(*name, value.clone());
    }
    substitute_value(&mut document, &env);
    version::from_yaml_value(ArtifactKind::Sample, &file, document, on_parse)
}

/// [`load_sample_manifest_with_extras`] with no extras — `--sample` mode and
/// the `--emit` dispatcher.
///
/// # Errors
///
/// Same as [`load_sample_manifest_with_extras`].
pub fn load_sample_manifest(path: &Path) -> Result<SampleManifest> {
    load_sample_manifest_with_extras(path, &[])
}

#[cfg(test)]
mod tests {
    use std::error::Error as StdError;
    use std::result::Result as StdResult;

    use std::env;

    use super::*;

    type TestResult = StdResult<(), Box<dyn StdError>>;

    #[test]
    fn extract_yaml_block_returns_body_between_fences() -> TestResult {
        let md = "# Title\n\n```yaml\nversion: 1\nname: smoke\n```\n\nMore prose.";
        let body = extract_yaml_block(md).ok_or("expected a yaml block")?;
        assert_eq!(body, "version: 1\nname: smoke\n");
        Ok(())
    }

    #[test]
    fn extract_yaml_block_accepts_yml_tag() -> TestResult {
        let md = "```yml\nversion: 1\n```\n";
        let body = extract_yaml_block(md).ok_or("expected a yml block")?;
        assert_eq!(body, "version: 1\n");
        Ok(())
    }

    #[test]
    fn extract_yaml_block_tolerates_crlf_and_indented_fences() -> TestResult {
        let md = "prose\r\n  ```yaml\r\nversion: 1\r\n  ```\r\n";
        let body = extract_yaml_block(md).ok_or("expected a yaml block")?;
        assert_eq!(body, "version: 1\r\n");
        Ok(())
    }

    #[test]
    fn front_matter_block_returns_the_lines_between_the_opening_rules() -> TestResult {
        let md = "\n---\nversion: 1\napp: Health\n---\n\n# Health\n\n---\n";
        let body = front_matter_block(md).ok_or("expected front matter")?;
        assert_eq!(body, "version: 1\napp: Health\n");
        Ok(())
    }

    #[test]
    fn front_matter_block_needs_an_opening_and_a_closing_rule() {
        assert!(front_matter_block("# Title\n---\nversion: 1\n---\n").is_none());
        assert!(front_matter_block("---\nversion: 1\n").is_none());
        assert!(front_matter_block("```yaml\nversion: 1\n```\n").is_none());
    }

    #[test]
    fn extract_yaml_block_ignores_untagged_fences() {
        let md = "prose\n\n```\nnot yaml\n```\n";
        assert!(extract_yaml_block(md).is_none());
    }

    #[test]
    fn extract_yaml_block_returns_first_block_when_multiple() -> TestResult {
        let md = "```yaml\nfirst: yes\n```\n\n```yaml\nsecond: yes\n```\n";
        let body = extract_yaml_block(md).ok_or("expected a yaml block")?;
        assert_eq!(body, "first: yes\n");
        Ok(())
    }

    #[test]
    fn parses_full_manifest() -> TestResult {
        let yaml = r#"
version: 1
name: spring-boot-chat
description: |
  Boot the chat sample, run smoke scenarios.
session:
  boot:
    command: "java -jar target/spring-boot-chat.jar"
    cwd: "samples/spring-boot-chat"
    env:
      SPRING_PROFILES_ACTIVE: ci
  scenarios:
    must_pass:
      - connect-then-broadcast.yaml
    nice_to_pass:
      - slow-network.yaml
"#;
        let manifest: SampleManifest = serde_norway::from_str(yaml)?;
        assert_eq!(manifest.version, ArtifactKind::Sample.current());
        assert_eq!(manifest.name.as_deref(), Some("spring-boot-chat"));
        assert_eq!(
            manifest.session.boot.command,
            "java -jar target/spring-boot-chat.jar"
        );
        assert_eq!(manifest.session.scenarios.must_pass.len(), 1);
        assert_eq!(manifest.session.scenarios.nice_to_pass.len(), 1);
        Ok(())
    }

    #[test]
    fn parses_minimal_manifest() -> TestResult {
        let yaml = r#"
version: 1
session:
  boot:
    command: "echo hi"
  scenarios:
    must_pass:
      - smoke.yaml
"#;
        let manifest: SampleManifest = serde_norway::from_str(yaml)?;
        assert_eq!(manifest.version, ArtifactKind::Sample.current());
        assert!(manifest.name.is_none());
        assert!(manifest.session.boot.cwd.is_none());
        assert!(manifest.session.boot.env.is_empty());
        assert_eq!(
            manifest.session.scenarios.nice_to_pass,
            Vec::<PathBuf>::new()
        );
        Ok(())
    }

    /// The locked spec gives `boot:` no runtime ceiling, so a `timeout_s:`
    /// there is an unknown key, refused rather than silently ignored.
    #[test]
    fn rejects_a_boot_timeout() -> TestResult {
        let yaml = "version: 1\nsession:\n  boot:\n    command: \"echo hi\"\n    timeout_s: 60\n  scenarios:\n    must_pass: []\n";
        let parsed = version::from_yaml_str::<SampleManifest>(
            ArtifactKind::Sample,
            "SAMPLE.md",
            yaml,
            |source| RunnerError::YamlParse {
                file: "SAMPLE.md".to_owned(),
                source,
            },
        );
        let Err(RunnerError::UnknownFields { keys, .. }) = parsed else {
            return Err(format!("expected UnknownFields, got {parsed:?}").into());
        };
        assert_eq!(keys, vec!["session.boot.timeout_s".to_owned()]);
        Ok(())
    }

    #[test]
    fn rejects_unknown_top_level_field() -> TestResult {
        let yaml = r#"
version: 1
session:
  boot:
    command: "echo hi"
  scenarios:
    must_pass: []
unknown_field: nope
"#;
        let parsed = version::from_yaml_str::<SampleManifest>(
            ArtifactKind::Sample,
            "SAMPLE.md",
            yaml,
            |source| RunnerError::YamlParse {
                file: "SAMPLE.md".to_owned(),
                source,
            },
        );
        let Err(RunnerError::UnknownFields { keys, .. }) = parsed else {
            return Err(format!("expected UnknownFields, got {parsed:?}").into());
        };
        assert_eq!(keys, vec!["unknown_field".to_owned()]);
        Ok(())
    }

    #[test]
    fn load_sample_manifest_substitutes_env_vars_in_yaml_body() -> TestResult {
        let tmp = tempfile::tempdir()?;
        let sample_md = tmp.path().join("SAMPLE.md");
        let markdown = "# Sample\n\n```yaml\nversion: 1\nname: sub-test\nsession:\n  boot:\n    command: \"java -jar app.jar\"\n    cwd: \"${TEST_HOME:-default-cwd}\"\n  scenarios:\n    must_pass:\n      - smoke.yaml\n```\n";
        fs::write(&sample_md, markdown)?;

        // Substitution via extras (no process-env mutation — keep tests hermetic).
        let with_value = load_sample_manifest_with_extras(
            &sample_md,
            &[("TEST_HOME", "/tmp/atmosphere-test-home".to_owned())],
        )?;
        assert_eq!(
            with_value.session.boot.cwd.as_deref(),
            Some("/tmp/atmosphere-test-home")
        );

        // Default-fallback when the var is absent from extras and process env.
        let with_default = load_sample_manifest_with_extras(&sample_md, &[])?;
        // Skip the assertion if a real TEST_HOME leaked in from the developer's
        // environment — the substitution semantics are exercised by the value
        // branch above either way.
        if env::var("TEST_HOME").is_err() {
            assert_eq!(
                with_default.session.boot.cwd.as_deref(),
                Some("default-cwd")
            );
        }
        Ok(())
    }
}
