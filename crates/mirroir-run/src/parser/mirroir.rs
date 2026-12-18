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
// ABOUTME: Parser for `.mirroir/mirroir.yaml` — the plan that lists samples + archetype refs.
// ABOUTME: Validates exactly-one-of(archetypes, local), exactly one archetype, unique path-safe names, ref syntax.

use std::collections::{HashMap, HashSet};
use std::iter;
use std::path::PathBuf;

use serde::Deserialize;

use crate::error::{Result, RunnerError};
use crate::mirroir::error::MirroirError;

pub use crate::parser::mirroir_plan::{ArchetypeRef, ArchetypeRefKind};
use crate::parser::scenario_set::ScenarioSet;
use crate::parser::version::{self, ArtifactKind, SchemaVersion};

/// Top-level shape of `<repo>/.mirroir/mirroir.yaml`.
///
/// The plan is the contract between the consumer repository and the runner.
/// Each plan entry declares either a pack-resolved archetype (with per-instance
/// overrides) or a fully-local sample definition.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MirroirConfig {
    /// Schema version, gated by [`ArtifactKind::MirroirConfig`].
    pub version: SchemaVersion,
    /// Human-readable suite name.
    pub name: Option<String>,
    /// Multi-line description.
    pub description: Option<String>,
    /// Default scenario tier when `--scenarios` is omitted.
    pub default_set: Option<ScenarioSet>,
    /// The plan itself — `must_pass` + `nice_to_pass` tiers.
    pub plan: Plan,
    /// Suite-level env merged into every sample's boot (per-sample wins on key conflict).
    pub env: HashMap<String, String>,
}

/// Two-tier scenario plan. Each tier is an ordered list of plan entries.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Plan {
    /// Samples whose failure blocks the suite.
    pub must_pass: Vec<PlanEntry>,
    /// Samples whose failure is informational (do not block).
    pub nice_to_pass: Vec<PlanEntry>,
}

/// One sample in the plan.
///
/// Exactly one of `source = Archetypes` or `source = Local` is set — the
/// raw YAML's `archetypes:` and `local:` fields are validated as mutually
/// exclusive at parse time.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PlanEntry {
    /// Unique name within the plan. Used as the `.mirroir/.build/<name>/` directory.
    pub name: String,
    /// Where the sample's APP/SKILL/scenarios come from.
    pub source: PlanEntrySource,
    /// Subset of the archetype's `provides.flows`. Empty for `Local` sources.
    pub flows: Vec<String>,
    /// Variable substitutions applied to archetype-sourced files.
    pub vars: HashMap<String, String>,
    /// Per-instance boot wiring.
    pub boot: PlanEntryBoot,
    /// True only in `mirroir.local.yaml` overrides — excludes the entry from the run.
    pub skip: bool,
}

/// Either-or origin of a plan entry's artifacts.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PlanEntrySource {
    /// Exactly one archetype, by construction: see [`Self::archetype`].
    Archetype {
        /// The parsed reference.
        reference: ArchetypeRef,
    },
    /// Path to a self-contained local sample under `<repo>/.mirroir/`.
    Local {
        /// Repo-relative path (relative to `<repo>/.mirroir/`).
        path: PathBuf,
    },
}

/// Boot wiring for one plan entry. Flattens what would otherwise be split
/// across `boot:` (command/cwd/env) and `session:` (`boot_once`/`ready_port`)
/// in a standalone `SAMPLE.md`. The compose layer separates these back out
/// when emitting `.mirroir/.build/<sample>/SAMPLE.md`.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct PlanEntryBoot {
    /// Shell-words-tokenized command line.
    pub command: String,
    /// Working directory for the boot subprocess. Supports `${VAR}` substitution.
    #[serde(default)]
    pub cwd: Option<String>,
    /// Environment overrides for the boot subprocess.
    #[serde(default)]
    pub env: HashMap<String, String>,
    /// When true, boot once across all scenarios in this sample.
    #[serde(default = "default_boot_once")]
    pub boot_once: bool,
    /// TCP port the runner waits on after boot.
    #[serde(default)]
    pub boot_ready_port: Option<u16>,
    /// Boot-ready wait timeout in seconds. Defaults to 60 when port is set.
    #[serde(default)]
    pub boot_ready_timeout_s: Option<u32>,
}

const fn default_boot_once() -> bool {
    true
}

// ─────────────────────────────────────────────────────────────────────────────
// Raw deserialization shapes — flat YAML mapping for `mirroir.yaml`.
// Validation is applied in `try_from` impls below.
// ─────────────────────────────────────────────────────────────────────────────

#[derive(Debug, Clone, Deserialize)]
struct MirroirConfigRaw {
    version: SchemaVersion,
    #[serde(default)]
    name: Option<String>,
    #[serde(default)]
    description: Option<String>,
    #[serde(default)]
    default_set: Option<ScenarioSet>,
    #[serde(default)]
    plan: PlanRaw,
    #[serde(default)]
    env: HashMap<String, String>,
}

#[derive(Debug, Clone, Deserialize, Default)]
struct PlanRaw {
    #[serde(default)]
    must_pass: Vec<PlanEntryRaw>,
    #[serde(default)]
    nice_to_pass: Vec<PlanEntryRaw>,
}

#[derive(Debug, Clone, Deserialize)]
struct PlanEntryRaw {
    name: String,
    #[serde(default)]
    archetypes: Option<Vec<String>>,
    #[serde(default)]
    local: Option<PathBuf>,
    #[serde(default)]
    flows: Vec<String>,
    #[serde(default)]
    vars: HashMap<String, String>,
    boot: PlanEntryBoot,
    #[serde(default)]
    skip: bool,
}

/// Parse a `mirroir.yaml` body into a validated [`MirroirConfig`].
///
/// The input should be the YAML content (no markdown frontmatter
/// stripping — `mirroir.yaml` is a pure YAML file, not a fenced block).
///
/// # Errors
///
/// * [`RunnerError::YamlParse`] when serde rejects the input.
/// * [`RunnerError::UnsupportedVersion`] when the `version:` major is unsupported.
/// * [`RunnerError::UnknownFields`] for keys the plan schema does not define.
/// * [`MirroirError::InvalidArchetypeRef`] for malformed refs.
/// * [`MirroirError::CompositionUnsupported`] for `archetypes.len() > 1`.
/// * [`MirroirError::DuplicatePlanEntry`] when two entries share a name.
/// * [`MirroirError::UnsafePlanEntryPath`] for a name or flow that is not one
///   path component.
/// * [`MirroirError::PlanEntryAmbiguous`] when neither/both of
///   `archetypes` and `local` are set.
pub fn parse_mirroir_config(source_label: &str, yaml: &str) -> Result<MirroirConfig> {
    let raw: MirroirConfigRaw =
        version::from_yaml_str(ArtifactKind::MirroirConfig, source_label, yaml, |source| {
            RunnerError::YamlParse {
                file: source_label.to_owned(),
                source,
            }
        })?;

    let plan = Plan {
        must_pass: raw
            .plan
            .must_pass
            .into_iter()
            .map(PlanEntry::try_from_raw)
            .collect::<Result<Vec<_>>>()?,
        nice_to_pass: raw
            .plan
            .nice_to_pass
            .into_iter()
            .map(PlanEntry::try_from_raw)
            .collect::<Result<Vec<_>>>()?,
    };

    check_unique_names(&plan)?;

    Ok(MirroirConfig {
        version: raw.version,
        name: raw.name,
        description: raw.description,
        default_set: raw.default_set,
        plan,
        env: raw.env,
    })
}

impl PlanEntry {
    fn try_from_raw(raw: PlanEntryRaw) -> Result<Self> {
        let source = match (raw.archetypes, raw.local) {
            (Some(refs), None) => PlanEntrySource::archetype(&raw.name, &refs)?,
            (None, Some(path)) => PlanEntrySource::Local { path },
            (Some(_), Some(_)) => {
                return Err(MirroirError::PlanEntryAmbiguous {
                    entry_name: raw.name,
                    reason: "both `archetypes:` and `local:` are set; pick one".to_owned(),
                }
                .into());
            }
            (None, None) => {
                return Err(MirroirError::PlanEntryAmbiguous {
                    entry_name: raw.name,
                    reason: "neither `archetypes:` nor `local:` is set; one is required".to_owned(),
                }
                .into());
            }
        };

        let entry = Self {
            name: raw.name,
            source,
            flows: raw.flows,
            vars: raw.vars,
            boot: raw.boot,
            skip: raw.skip,
        };
        entry.check_paths()?;
        Ok(entry)
    }

    /// Check that the entry's name and every flow are one path component:
    /// both become file names under `.mirroir/.build/`.
    ///
    /// # Errors
    ///
    /// [`MirroirError::UnsafePlanEntryPath`] naming the first offending value.
    pub fn check_paths(&self) -> Result<()> {
        let values =
            iter::once(("name", &self.name)).chain(self.flows.iter().map(|flow| ("flows", flow)));
        for (field, value) in values {
            if !is_one_path_component(value) {
                return Err(MirroirError::UnsafePlanEntryPath {
                    entry_name: self.name.clone(),
                    field,
                    value: value.clone(),
                }
                .into());
            }
        }
        Ok(())
    }
}

impl PlanEntrySource {
    /// The archetype source of an entry that wrote `archetypes: [...]` — the
    /// one constructor both `mirroir.yaml` and `mirroir.local.yaml` use.
    ///
    /// # Errors
    ///
    /// * [`MirroirError::PlanEntryAmbiguous`] for an empty list.
    /// * [`MirroirError::CompositionUnsupported`] for more than one reference.
    /// * [`MirroirError::InvalidArchetypeRef`] for a malformed reference.
    pub fn archetype(entry_name: &str, refs: &[String]) -> Result<Self> {
        match refs {
            [one] => Ok(Self::Archetype {
                reference: ArchetypeRef::parse(one)?,
            }),
            [] => Err(MirroirError::PlanEntryAmbiguous {
                entry_name: entry_name.to_owned(),
                reason: "`archetypes:` is present but empty".to_owned(),
            }
            .into()),
            many => Err(MirroirError::CompositionUnsupported {
                entry_name: entry_name.to_owned(),
                count: many.len(),
            }
            .into()),
        }
    }
}

/// Whether `value` names exactly one entry of a directory: not empty, not
/// `.` or `..`, and free of `/` and `\`.
fn is_one_path_component(value: &str) -> bool {
    !value.is_empty() && value != "." && value != ".." && !value.contains(['/', '\\'])
}

/// Refuse a plan whose tiers repeat an entry name.
///
/// # Errors
///
/// [`MirroirError::DuplicatePlanEntry`] naming the first repeated name.
pub fn check_unique_names(plan: &Plan) -> Result<()> {
    let mut seen = HashSet::new();
    for entry in plan.must_pass.iter().chain(&plan.nice_to_pass) {
        if !seen.insert(entry.name.as_str()) {
            return Err(MirroirError::DuplicatePlanEntry {
                entry_name: entry.name.clone(),
            }
            .into());
        }
    }
    Ok(())
}

#[cfg(test)]
#[path = "mirroir_tests.rs"]
mod tests;
