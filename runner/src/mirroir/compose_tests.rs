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
// ABOUTME: Tests for composing a plan entry into `.mirroir/.build/<name>/` — substituted scenarios,
// ABOUTME: the SAMPLE.md contract read back through its parser, and archetype env defaults.

use std::error::Error as StdError;
use std::fs;
use std::io;
use std::result::Result as StdResult;

use super::*;
use crate::mirroir::compose_synth::{substitute_markdown_with_yaml, substitute_yaml_text};
use crate::mirroir::resolve::{ArchetypeOrigin, ResolvedArchetype};
use crate::parser::archetype::parse_archetype_manifest;
use crate::parser::env::Environment;
use crate::parser::mirroir::{
    ArchetypeRef, ArchetypeRefKind, PlanEntry, PlanEntryBoot, PlanEntrySource,
};
use crate::parser::sample::load_sample_manifest;

type TestResult = StdResult<(), Box<dyn StdError>>;

fn write_archetype_tree(dir: &Path) -> io::Result<()> {
    fs::create_dir_all(dir.join("scenarios"))?;
    fs::write(
        dir.join("archetype.md"),
        "```yaml\nversion: 1\nname: test/sample\narchetype_version: 1.0.0\nprovides:\n  flows:\n    - chat-stream\n```\n",
    )?;
    fs::write(
        dir.join("APP.md"),
        "# Test App\n\n```yaml\nversion: 1\napp: test\nsurface: web\nurl: \"http://127.0.0.1:${PORT}/\"\n```\n\nProse follows.",
    )?;
    fs::write(
        dir.join("scenarios/chat-stream.yaml"),
        "version: 1\nname: chat-stream\nsteps:\n  - target: { kind: web, url: \"http://127.0.0.1:${PORT}/console/\" }\n  - type: \"${MESSAGE:-hello}\"\n",
    )?;
    Ok(())
}

fn fixture_resolved(dir: &Path) -> StdResult<ResolvedArchetype, Box<dyn StdError>> {
    let raw = fs::read_to_string(dir.join("archetype.md"))?;
    let manifest = parse_archetype_manifest("archetype.md", &raw)?;
    Ok(ResolvedArchetype {
        origin: ArchetypeOrigin::Pack {
            pack: "test-pack".to_owned(),
            name: "test/sample".to_owned(),
            version: "1.0.0".to_owned(),
        },
        manifest,
        directory: dir.to_path_buf(),
    })
}

fn fixture_entry(name: &str, port: &str) -> PlanEntry {
    let archetype_ref = ArchetypeRef {
        kind: ArchetypeRefKind::Pack,
        pack: Some("test-pack".to_owned()),
        name: "test/sample".to_owned(),
        version: Some("1.0.0".to_owned()),
    };
    let mut vars = HashMap::new();
    vars.insert("PORT".to_owned(), port.to_owned());
    PlanEntry {
        name: name.to_owned(),
        source: PlanEntrySource::Archetype {
            reference: archetype_ref,
        },
        flows: vec!["chat-stream".to_owned()],
        vars,
        boot: PlanEntryBoot {
            command: "echo hi".to_owned(),
            cwd: Some("${CWD_FALLBACK:-/tmp}".to_owned()),
            env: HashMap::new(),
            boot_once: true,
            boot_ready_port: Some(port.parse::<u16>().unwrap_or(8080)),
            boot_ready_timeout_s: Some(120),
        },
        skip: false,
    }
}

#[test]
fn compose_writes_scenarios_with_substituted_vars() -> TestResult {
    let tmp = tempfile::tempdir()?;
    let project = tmp.path().join("proj");
    fs::create_dir_all(&project)?;
    let archetype_dir = tmp.path().join("arch");
    write_archetype_tree(&archetype_dir)?;

    let entry = fixture_entry("sample-a", "8080");
    let resolved = fixture_resolved(&archetype_dir)?;
    let suite_env = HashMap::new();
    let composed = compose_sample(&entry, &suite_env, Some(&resolved), &project)?;
    assert!(!composed.local);

    let scenario = fs::read_to_string(composed.directory.join("scenarios/chat-stream.yaml"))?;
    assert!(scenario.contains("http://127.0.0.1:8080/console/"));
    assert!(scenario.contains("type: hello"));
    Ok(())
}

#[test]
fn compose_emits_sample_md_with_boot_wiring() -> TestResult {
    let tmp = tempfile::tempdir()?;
    let project = tmp.path().join("proj");
    fs::create_dir_all(&project)?;
    let archetype_dir = tmp.path().join("arch");
    write_archetype_tree(&archetype_dir)?;
    let entry = fixture_entry("sample-b", "9090");
    let resolved = fixture_resolved(&archetype_dir)?;
    let composed = compose_sample(&entry, &HashMap::new(), Some(&resolved), &project)?;
    let manifest = load_sample_manifest(&composed.directory.join("SAMPLE.md"))?;
    assert_eq!(manifest.version, ArtifactKind::Sample.current());
    assert_eq!(manifest.name.as_deref(), Some("sample-b"));
    assert_eq!(manifest.session.boot.command, "echo hi");
    assert_eq!(manifest.session.boot_ready_port, Some(9090));
    assert_eq!(
        manifest.session.scenarios.must_pass,
        vec![PathBuf::from("scenarios/chat-stream.yaml")]
    );
    Ok(())
}

/// A value the YAML emitter must quote — `: `, `#`, a leading space, a
/// newline, a `${...}` that is not ours — survives the round trip intact.
#[test]
fn sample_md_round_trips_values_that_need_quoting() -> TestResult {
    let tmp = tempfile::tempdir()?;
    let project = tmp.path().join("proj");
    fs::create_dir_all(&project)?;
    let archetype_dir = tmp.path().join("arch");
    write_archetype_tree(&archetype_dir)?;
    let mut entry = fixture_entry("sample-q", "9091");
    let awkward = " sh -c 'echo a: b # c\n'";
    entry.boot.command = awkward.to_owned();
    entry
        .boot
        .env
        .insert("KEY: X".to_owned(), "- [not, a, list]".to_owned());
    let resolved = fixture_resolved(&archetype_dir)?;
    let composed = compose_sample(&entry, &HashMap::new(), Some(&resolved), &project)?;
    let manifest = load_sample_manifest(&composed.directory.join("SAMPLE.md"))?;
    assert_eq!(manifest.session.boot.command, awkward);
    assert_eq!(
        manifest.session.boot.env.get("KEY: X").map(String::as_str),
        Some("- [not, a, list]")
    );
    Ok(())
}

#[test]
fn local_entry_returns_source_path_directly() -> TestResult {
    let tmp = tempfile::tempdir()?;
    let project = tmp.path();
    let apps_dir = project.join(".mirroir/apps/legacy");
    fs::create_dir_all(&apps_dir)?;
    fs::write(apps_dir.join("SAMPLE.md"), "version: 1\nplan: {}")?;

    let entry = PlanEntry {
        name: "legacy".to_owned(),
        source: PlanEntrySource::Local {
            path: PathBuf::from("apps/legacy"),
        },
        flows: vec![],
        vars: HashMap::new(),
        boot: PlanEntryBoot {
            command: "echo".to_owned(),
            cwd: None,
            env: HashMap::new(),
            boot_once: true,
            boot_ready_port: None,
            boot_ready_timeout_s: None,
        },
        skip: false,
    };
    let composed = compose_sample(&entry, &HashMap::new(), None, project)?;
    assert!(composed.local);
    assert_eq!(composed.directory, apps_dir);
    Ok(())
}

#[test]
fn compose_folds_required_env_defaults_into_sample() -> TestResult {
    let tmp = tempfile::tempdir()?;
    let project = tmp.path().join("proj");
    fs::create_dir_all(&project)?;
    let archetype_dir = tmp.path().join("arch");
    write_archetype_tree(&archetype_dir)?;
    // Re-author the manifest with a requires.env default + a defaultless var.
    fs::write(
        archetype_dir.join("archetype.md"),
        "```yaml\nversion: 1\nname: test/sample\narchetype_version: 1.0.0\nrequires:\n  env:\n    - name: LLM_MODE\n      default: fake\n    - name: RUNTIME_SECRET\nprovides:\n  flows:\n    - chat-stream\n```\n",
    )?;
    let resolved = fixture_resolved(&archetype_dir)?;

    // Entry omits LLM_MODE → archetype default lands in the synthesized boot.env.
    let entry = fixture_entry("sample-env", "8080");
    let composed = compose_sample(&entry, &HashMap::new(), Some(&resolved), &project)?;
    let manifest = load_sample_manifest(&composed.directory.join("SAMPLE.md"))?;
    assert_eq!(
        manifest
            .session
            .boot
            .env
            .get("LLM_MODE")
            .map(String::as_str),
        Some("fake")
    );
    // A declared var without a default is not invented.
    assert!(!manifest.session.boot.env.contains_key("RUNTIME_SECRET"));

    // Explicit boot.env wins over the archetype default.
    let mut entry_override = fixture_entry("sample-env-override", "8080");
    entry_override
        .boot
        .env
        .insert("LLM_MODE".to_owned(), "real".to_owned());
    let composed2 = compose_sample(&entry_override, &HashMap::new(), Some(&resolved), &project)?;
    let manifest2 = load_sample_manifest(&composed2.directory.join("SAMPLE.md"))?;
    assert_eq!(
        manifest2
            .session
            .boot
            .env
            .get("LLM_MODE")
            .map(String::as_str),
        Some("real")
    );
    Ok(())
}

/// The spec's `cli` archetype captures a path in one step and removes it in a
/// later `kill:` cleanup. Composition runs before the capture exists, so it
/// must leave that placeholder for dispatch instead of expanding it to "".
#[test]
fn compose_keeps_a_captured_placeholder_for_dispatch() -> TestResult {
    let env = Environment::from_vars(HashMap::from([("BIN".to_owned(), "./cli".to_owned())]));
    let scenario = "version: 1\nname: cli\nsteps:\n  - spawn: { id: tmp, command: \"${BIN} mktemp\", capture_stdout: tmpdir_path }\n  - kill: { id: tmp, cleanup: \"rm -rf ${tmpdir_path}\" }\n";
    let composed = substitute_yaml_text(scenario, &env)?;
    assert!(composed.contains("./cli mktemp"), "{composed}");
    assert!(composed.contains("rm -rf ${tmpdir_path}"), "{composed}");
    Ok(())
}

#[test]
fn a_flow_the_archetype_does_not_provide_is_refused_by_name() -> TestResult {
    let tmp = tempfile::tempdir()?;
    let project = tmp.path().join("proj");
    fs::create_dir_all(&project)?;
    let archetype_dir = tmp.path().join("arch");
    write_archetype_tree(&archetype_dir)?;
    let mut entry = fixture_entry("sample-a", "8080");
    entry.flows = vec!["absent".to_owned()];
    let resolved = fixture_resolved(&archetype_dir)?;
    match compose_sample(&entry, &HashMap::new(), Some(&resolved), &project) {
        Err(RunnerError::Mirroir(MirroirError::FlowNotProvided { flow, .. }))
            if flow == "absent" =>
        {
            Ok(())
        }
        other => Err(format!("expected FlowNotProvided, got {other:?}").into()),
    }
}

/// An APP.md written on Windows (CRLF) or with an indented fence still has
/// its yaml block found and substituted, and its prose left as written.
#[test]
fn a_crlf_or_indented_fence_is_still_substituted() -> TestResult {
    let env = Environment::from_vars(HashMap::from([("PORT".to_owned(), "9090".to_owned())]));
    for markdown in [
        "# App\r\n\r\n```yaml\r\nurl: \"http://127.0.0.1:${PORT}/\"\r\n```\r\nProse ${PORT}.\r\n",
        "# App\n\n  ```yaml\n  url: \"http://127.0.0.1:${PORT}/\"\n  ```\nProse ${PORT}.\n",
    ] {
        let composed = substitute_markdown_with_yaml(markdown, &env)?;
        if !composed.contains("http://127.0.0.1:9090/") || !composed.contains("Prose ${PORT}.") {
            return Err(format!("not substituted in its block only: {composed:?}").into());
        }
    }
    Ok(())
}
