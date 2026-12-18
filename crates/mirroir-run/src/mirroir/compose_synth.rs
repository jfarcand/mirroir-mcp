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
// ABOUTME: ${VAR} substitution + SAMPLE.md synthesis helpers for compose.
// ABOUTME: Builds the layered substitution env, rewrites fenced-yaml blocks, and renders the SAMPLE.md contract.

use std::collections::HashMap;
use std::fmt::Write as _;
use std::path::PathBuf;

use serde::Serialize;
use serde_norway::Value;

use crate::error::{Result, RunnerError};
use crate::parser::archetype::ArchetypeRequiredVar;
use crate::parser::env::Environment;
use crate::parser::mirroir::PlanEntry;
use crate::parser::sample::{Boot, SampleManifest, Scenarios, Session, fenced_yaml_span};
use crate::parser::scenario::captured_names;
use crate::parser::substitute::substitute_value;
use crate::parser::version::ArtifactKind;

/// Build the layered `${VAR}` substitution environment for a plan entry.
///
/// Precedence (lowest → highest): process env, archetype defaults, suite env,
/// `entry.boot.env`, then `entry.vars` (instance wins).
#[must_use]
pub fn build_substitution_env(
    entry: &PlanEntry,
    suite_env: &HashMap<String, String>,
    archetype_required_vars: &[ArchetypeRequiredVar],
) -> Environment {
    let mut env = Environment::from_process();
    for spec in archetype_required_vars {
        if let Some(default) = &spec.default {
            env.set(spec.name.clone(), default.clone());
        }
    }
    for (k, v) in suite_env.iter().chain(&entry.boot.env).chain(&entry.vars) {
        env.set(k.clone(), v.clone());
    }
    env
}

/// Substitute a markdown file's fenced yaml block while preserving the surrounding prose.
///
/// # Errors
///
/// Propagates [`RunnerError::YamlParse`] when the fenced body fails to parse or
/// re-serialize during substitution.
pub fn substitute_markdown_with_yaml(raw: &str, env: &Environment) -> Result<String> {
    let Some(span) = fenced_yaml_span(raw) else {
        // No yaml block — substitute nothing; return the markdown verbatim.
        return Ok(raw.to_owned());
    };
    let substituted_body = substitute_yaml_text(&raw[span.clone()], env)?;
    let mut out = String::with_capacity(raw.len() + substituted_body.len());
    out.push_str(&raw[..span.start]);
    out.push_str(&substituted_body);
    out.push_str(&raw[span.end..]);
    Ok(out)
}

/// Substitute a plain yaml string: parse → walk → re-serialize.
///
/// # Errors
///
/// Propagates [`RunnerError::YamlParse`] on parse or serialize failure.
///
/// A name a scenario's `spawn:` binds with `capture_stdout:` is left as
/// written: its value exists only once the run reaches that step.
pub fn substitute_yaml_text(yaml: &str, env: &Environment) -> Result<String> {
    let mut value: Value =
        serde_norway::from_str(yaml).map_err(|source| RunnerError::YamlParse {
            file: "(compose-substitute)".to_owned(),
            source,
        })?;
    let mut env = env.clone();
    env.defer(captured_names(&value));
    substitute_value(&mut value, &env);
    to_yaml(&value, "(compose-substitute serialize)")
}

/// Render the SAMPLE.md contract from a plan entry's boot block + flow list.
///
/// The manifest is the [`SampleManifest`] the runner parses back, serialized
/// by serde, so every scalar is quoted by the YAML emitter and the contract
/// cannot drift from the schema.
///
/// # Errors
///
/// [`RunnerError::YamlParse`] when the manifest does not serialize, and
/// [`RunnerError::Format`] when the document cannot be assembled.
pub fn synthesize_sample_md(entry: &PlanEntry, env: &Environment) -> Result<String> {
    let manifest = SampleManifest {
        version: ArtifactKind::Sample.current(),
        name: Some(entry.name.clone()),
        description: None,
        session: Session {
            boot: Boot {
                command: entry.boot.command.clone(),
                // Substitute ${VAR} in cwd so SAMPLE.md is fully concrete.
                cwd: entry.boot.cwd.as_deref().map(|cwd| env.expand(cwd)),
                env: entry.boot.env.clone(),
            },
            scenarios: Scenarios {
                must_pass: entry
                    .flows
                    .iter()
                    .map(|flow| PathBuf::from("scenarios").join(format!("{flow}.yaml")))
                    .collect(),
                nice_to_pass: Vec::new(),
            },
            boot_once: entry.boot.boot_once,
            boot_ready_port: entry.boot.boot_ready_port,
            boot_ready_timeout_s: entry.boot.boot_ready_timeout_s,
        },
    };
    let yaml = to_yaml(&manifest, "(compose SAMPLE.md)")?;

    let mut out = String::new();
    writeln!(out, "# {name}", name = entry.name)?;
    writeln!(out)?;
    writeln!(
        out,
        "Composed by mirroir-run. Do not hand-edit; regenerate with `mirroir-run --recompose`."
    )?;
    writeln!(out)?;
    writeln!(out, "```yaml")?;
    out.push_str(&yaml);
    writeln!(out, "```")?;
    Ok(out)
}

fn to_yaml<T: Serialize>(value: &T, label: &str) -> Result<String> {
    serde_norway::to_string(value).map_err(|source| RunnerError::YamlParse {
        file: label.to_owned(),
        source,
    })
}
