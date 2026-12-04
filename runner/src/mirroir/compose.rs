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
// ABOUTME: Compose archetype + plan entry → ready-to-replay `.mirroir/.build/<sample>/` tree.
// ABOUTME: Post-parse ${VAR} substitution on every source file; content-addressed cache (sha256 + mtime fast-path).

use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};

use jiff::Timestamp;

use crate::error::{Result, RunnerError};
use crate::mirroir::compose_cache::{
    COMPOSE_MANIFEST_FILE, ComposeManifest, ComposeManifestArchetype, ComposeManifestInstance,
    SourceFileRecord, archetype_version, hash_plan_entry,
};
use crate::mirroir::compose_synth::{
    build_substitution_env, substitute_markdown_with_yaml, substitute_yaml_text,
    synthesize_sample_md,
};
use crate::mirroir::error::MirroirError;
use crate::mirroir::resolve::ResolvedArchetype;
use crate::parser::archetype::ArchetypeRequiredEnv;
use crate::parser::compiled::sha256_hex;
use crate::parser::mirroir::{PlanEntry, PlanEntrySource};
use crate::parser::version::ArtifactKind;

pub use crate::mirroir::compose_cache::compose_needed;

/// Directory name (under `.mirroir/`) where composed artifacts land.
pub const BUILD_DIR: &str = ".build";

/// Where the composed `<sample>/` tree for `entry` lives.
#[must_use]
pub fn build_dir_for(entry: &PlanEntry, project_root: &Path) -> PathBuf {
    project_root
        .join(".mirroir")
        .join(BUILD_DIR)
        .join(&entry.name)
}

/// Top-level outcome of [`compose_sample`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ComposedSample {
    /// Directory mirroir-run consumes via `run_sample`. For local: entries this
    /// is the source path (no build/ copy); for archetype-extending entries
    /// it's `<project>/.mirroir/.build/<entry.name>/`.
    pub directory: PathBuf,
    /// True when the sample was authored fully under `.mirroir/apps/<...>` and
    /// compose was a no-op. Useful for diagnostics + telemetry.
    pub local: bool,
}

/// Compose `entry` into `<repo>/.mirroir/.build/<entry.name>/` from `resolved`.
///
/// For `PlanEntrySource::Local` entries, compose is a passthrough — the
/// returned [`ComposedSample::directory`] points at the source `.mirroir/<rel>/`
/// directory and no `.build/` tree is created.
///
/// For `PlanEntrySource::Archetypes` entries, compose:
/// 1. Substitutes `${VAR}` placeholders post-parse on every archetype source file.
/// 2. Writes `APP.md`, `SKILL.md`, `scenarios/<flow>.yaml` for each selected flow.
/// 3. Synthesizes a `SAMPLE.md` from the plan entry's boot + flow list.
/// 4. Records source-file sha256s + plan-entry hash in `.compose-manifest.json`.
///
/// # Errors
///
/// * [`RunnerError::Io`] for any read/write/mkdir failure.
/// * [`MirroirError::SampleMissing`] when a Local entry's path doesn't exist.
/// * [`MirroirError::ArchetypeUnresolved`] for an archetype entry composed
///   without its resolved archetype.
/// * [`MirroirError::FlowNotProvided`] for a flow the archetype has no file for.
pub fn compose_sample(
    entry: &PlanEntry,
    suite_env: &HashMap<String, String>,
    resolved: Option<&ResolvedArchetype>,
    project_root: &Path,
) -> Result<ComposedSample> {
    match &entry.source {
        PlanEntrySource::Local { path } => {
            let abs = project_root.join(".mirroir").join(path);
            if !abs.is_dir() {
                return Err(MirroirError::SampleMissing {
                    sample: entry.name.clone(),
                    expected_path: abs,
                }
                .into());
            }
            Ok(ComposedSample {
                directory: abs,
                local: true,
            })
        }
        PlanEntrySource::Archetype { .. } => {
            let resolved = resolved.ok_or_else(|| {
                RunnerError::Mirroir(MirroirError::ArchetypeUnresolved {
                    sample: entry.name.clone(),
                })
            })?;
            compose_archetype_entry(entry, suite_env, resolved, project_root)
        }
    }
}

fn compose_archetype_entry(
    entry: &PlanEntry,
    suite_env: &HashMap<String, String>,
    resolved: &ResolvedArchetype,
    project_root: &Path,
) -> Result<ComposedSample> {
    let build = build_dir_for(entry, project_root);
    if build.exists() {
        fs::remove_dir_all(&build).map_err(|source| RunnerError::Io {
            context: format!("clear stale build dir {}", build.display()),
            source,
        })?;
    }
    fs::create_dir_all(&build).map_err(|source| RunnerError::Io {
        context: format!("mkdir build dir {}", build.display()),
        source,
    })?;
    fs::create_dir_all(build.join("scenarios")).map_err(|source| RunnerError::Io {
        context: format!("mkdir scenarios dir {}", build.display()),
        source,
    })?;

    // Fold archetype-declared `requires.env` defaults into the effective
    // boot.env before substitution + SAMPLE.md synthesis. A default applies
    // only when the plan entry's boot.env omits that key; explicit boot.env
    // always wins. The original `entry` is kept for the plan-entry cache hash.
    let effective = apply_required_env_defaults(entry, &resolved.manifest.requires.env);
    let env = build_substitution_env(&effective, suite_env, &resolved.manifest.requires.vars);
    let mut source_records = Vec::new();

    // Copy + substitute APP.md and SKILL.md if present in the archetype.
    for fname in ["APP.md", "SKILL.md"] {
        let src = resolved.directory.join(fname);
        if src.is_file() {
            let bytes = fs::read(&src).map_err(|source| RunnerError::Io {
                context: format!("read archetype file {}", src.display()),
                source,
            })?;
            source_records.push(SourceFileRecord {
                path: PathBuf::from(fname),
                sha256: sha256_hex(&bytes),
            });
            let raw = String::from_utf8_lossy(&bytes).into_owned();
            let substituted = substitute_markdown_with_yaml(&raw, &env)?;
            fs::write(build.join(fname), substituted).map_err(|source| RunnerError::Io {
                context: format!("write composed {fname}"),
                source,
            })?;
        }
    }

    // Always include archetype.md as a provenance copy in source_records (not
    // emitted to .build/ — the runner doesn't read it).
    let archetype_md = resolved.directory.join("archetype.md");
    if archetype_md.is_file() {
        let bytes = fs::read(&archetype_md).map_err(|source| RunnerError::Io {
            context: format!("read archetype manifest {}", archetype_md.display()),
            source,
        })?;
        source_records.push(SourceFileRecord {
            path: PathBuf::from("archetype.md"),
            sha256: sha256_hex(&bytes),
        });
    }

    // For each selected flow, substitute its scenario YAML and write under build/scenarios/.
    for flow in &entry.flows {
        let src = resolved
            .directory
            .join("scenarios")
            .join(format!("{flow}.yaml"));
        if !src.is_file() {
            return Err(MirroirError::FlowNotProvided {
                sample: entry.name.clone(),
                flow: flow.clone(),
                archetype: resolved.manifest.name.clone(),
                path: src,
            }
            .into());
        }
        let bytes = fs::read(&src).map_err(|source| RunnerError::Io {
            context: format!("read flow scenario {}", src.display()),
            source,
        })?;
        source_records.push(SourceFileRecord {
            path: PathBuf::from("scenarios").join(format!("{flow}.yaml")),
            sha256: sha256_hex(&bytes),
        });
        let substituted = substitute_yaml_text(&String::from_utf8_lossy(&bytes), &env)?;
        let out = build.join("scenarios").join(format!("{flow}.yaml"));
        fs::write(&out, substituted).map_err(|source| RunnerError::Io {
            context: format!("write composed scenario {}", out.display()),
            source,
        })?;
    }

    // Synthesize SAMPLE.md from the plan entry's boot + flow list. Uses the
    // effective entry so archetype `requires.env` defaults reach boot.env.
    let sample_md = synthesize_sample_md(&effective, &env)?;
    fs::write(build.join("SAMPLE.md"), sample_md).map_err(|source| RunnerError::Io {
        context: "write composed SAMPLE.md".to_owned(),
        source,
    })?;

    // Write the compose manifest.
    let manifest = ComposeManifest {
        version: ArtifactKind::ComposeManifest.current(),
        composed_at: Timestamp::now(),
        archetype: ComposeManifestArchetype {
            reference: resolved.origin.to_string(),
            resolved_version: archetype_version(resolved),
            source_files: source_records,
        },
        instance: ComposeManifestInstance {
            name: entry.name.clone(),
            plan_entry_sha256: hash_plan_entry(entry),
        },
    };
    let manifest_json =
        serde_json::to_string_pretty(&manifest).map_err(|source| RunnerError::JsonEncode {
            context: "the compose manifest",
            source,
        })?;
    fs::write(build.join(COMPOSE_MANIFEST_FILE), manifest_json).map_err(|source| {
        RunnerError::Io {
            context: "write compose manifest".to_owned(),
            source,
        }
    })?;

    Ok(ComposedSample {
        directory: build,
        local: false,
    })
}

/// Clone `entry` with archetype `requires.env` defaults folded into `boot.env`
/// for any key the entry omits. Explicit `boot.env` values always win; a
/// declared env var with no `default` is left for the boot process to supply.
fn apply_required_env_defaults(
    entry: &PlanEntry,
    required_env: &[ArchetypeRequiredEnv],
) -> PlanEntry {
    let mut merged = entry.clone();
    for spec in required_env {
        if let Some(default) = &spec.default {
            merged
                .boot
                .env
                .entry(spec.name.clone())
                .or_insert_with(|| default.clone());
        }
    }
    merged
}

#[cfg(test)]
#[path = "compose_tests.rs"]
mod tests;
