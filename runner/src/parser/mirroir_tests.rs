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
// ABOUTME: Tests for the `mirroir.yaml` plan parser — entry sources, unique and path-safe names
// ABOUTME: and flows, the version gate, and the keys the plan schema refuses.

use std::error::Error as StdError;
use std::result::Result as StdResult;

use super::*;

type TestResult = StdResult<(), Box<dyn StdError>>;

#[test]
fn parses_minimal_mirroir_yaml() -> TestResult {
    let yaml = r#"
version: 1
plan:
  must_pass:
    - name: hello
      local: apps/hello
      boot:
        command: "echo hi"
"#;
    let config = parse_mirroir_config("test", yaml)?;
    assert_eq!(config.plan.must_pass.len(), 1);
    let entry = &config.plan.must_pass[0];
    assert_eq!(entry.name, "hello");
    let PlanEntrySource::Local { path } = &entry.source else {
        return Err(format!("expected Local, got {:?}", entry.source).into());
    };
    assert_eq!(path, &PathBuf::from("apps/hello"));
    assert_eq!(entry.boot.command, "echo hi");
    assert!(entry.boot.boot_once);
    Ok(())
}

#[test]
fn parses_archetype_entry_with_vars() -> TestResult {
    // Note: the cwd value uses a plain ${VAR} (not :-default) to avoid
    // the `literal_string_with_formatting_args` clippy lint catching
    // the literal `:-` inside a raw string at compile time.
    let yaml = r#"
version: 1
name: atmosphere
plan:
  must_pass:
    - name: spring-boot-ai-chat
      archetypes: [mirroir-skills/atmosphere/ai-console@v1]
      flows: [chat-stream]
      vars:
        PORT: "8080"
      boot:
        command: "./mvnw -q spring-boot:run -pl samples/spring-boot-ai-chat"
        cwd: "${ATMOSPHERE_HOME}"
        env:
          LLM_MODE: fake
        boot_ready_port: 8080
        boot_ready_timeout_s: 120
"#;
    let config = parse_mirroir_config("test", yaml)?;
    let entry = &config.plan.must_pass[0];
    assert_eq!(entry.flows, vec!["chat-stream".to_owned()]);
    assert_eq!(entry.vars.get("PORT").map(String::as_str), Some("8080"));
    let PlanEntrySource::Archetype { reference } = &entry.source else {
        return Err(format!("expected Archetype, got {:?}", entry.source).into());
    };
    assert_eq!(reference.pack.as_deref(), Some("mirroir-skills"));
    assert_eq!(reference.name, "atmosphere/ai-console");
    assert_eq!(reference.version.as_deref(), Some("v1"));
    Ok(())
}

#[test]
fn rejects_both_archetypes_and_local() -> TestResult {
    let yaml = r#"
version: 1
plan:
  must_pass:
    - name: bad
      archetypes: [mirroir-skills/foo/bar]
      local: apps/bad
      flows: [x]
      boot:
        command: "true"
"#;
    let Err(RunnerError::Mirroir(MirroirError::PlanEntryAmbiguous { entry_name, .. })) =
        parse_mirroir_config("test", yaml)
    else {
        return Err("expected MirroirPlanEntryAmbiguous".into());
    };
    assert_eq!(entry_name, "bad");
    Ok(())
}

#[test]
fn rejects_neither_archetypes_nor_local() {
    let yaml = r#"
version: 1
plan:
  must_pass:
    - name: bad
      boot:
        command: "true"
"#;
    assert!(matches!(
        parse_mirroir_config("test", yaml),
        Err(RunnerError::Mirroir(
            MirroirError::PlanEntryAmbiguous { .. }
        ))
    ));
}

#[test]
fn rejects_an_entry_naming_two_archetypes() -> TestResult {
    let yaml = r#"
version: 1
plan:
  must_pass:
    - name: composed
      archetypes:
        - mirroir-skills/a/one
        - mirroir-skills/b/two
      flows: [x]
      boot:
        command: "true"
"#;
    let Err(RunnerError::Mirroir(MirroirError::CompositionUnsupported { entry_name, count })) =
        parse_mirroir_config("test", yaml)
    else {
        return Err("expected MirroirCompositionUnsupported".into());
    };
    assert_eq!(entry_name, "composed");
    assert_eq!(count, 2);
    Ok(())
}

#[test]
fn rejects_unknown_keys_at_a_known_minor() -> TestResult {
    let yaml = "version: 1\nplan:\n  must_pass: []\n  must_pas: []\nunknown_field: yep\n";
    let Err(RunnerError::UnknownFields { keys, .. }) = parse_mirroir_config("test", yaml) else {
        return Err("expected UnknownFields".into());
    };
    assert_eq!(
        keys,
        vec!["plan.must_pas".to_owned(), "unknown_field".to_owned()]
    );
    Ok(())
}

#[test]
fn a_newer_minor_ignores_unknown_keys() -> TestResult {
    let yaml = "version: \"1.1\"\nplan:\n  must_pass: []\nadded_in_1_1: yep\n";
    let config = parse_mirroir_config("test", yaml)?;
    assert_eq!(config.version, SchemaVersion::new(1, 1));
    Ok(())
}

#[test]
fn a_newer_major_with_new_keys_is_unsupported_not_a_parse_error() -> TestResult {
    let yaml = "version: 2\nplan:\n  must_pass: []\nadded_in_2: yep\n";
    let Err(RunnerError::UnsupportedVersion { found, .. }) = parse_mirroir_config("test", yaml)
    else {
        return Err("expected UnsupportedVersion".into());
    };
    assert_eq!(found, SchemaVersion::new(2, 0));
    Ok(())
}

#[test]
fn rejects_two_entries_with_one_name() -> TestResult {
    let yaml = r#"
version: 1
plan:
  must_pass:
    - name: twin
      local: apps/a
      boot:
        command: "true"
  nice_to_pass:
    - name: twin
      local: apps/b
      boot:
        command: "true"
"#;
    let Err(RunnerError::Mirroir(MirroirError::DuplicatePlanEntry { entry_name })) =
        parse_mirroir_config("test", yaml)
    else {
        return Err("expected DuplicatePlanEntry".into());
    };
    assert_eq!(entry_name, "twin");
    Ok(())
}

/// Entry names and flows become paths under `.mirroir/.build/`; a separator
/// or a parent reference would write outside the entry's directory.
#[test]
fn rejects_names_and_flows_that_are_not_one_path_component() -> TestResult {
    for (name, flow, field) in [
        ("../escape", "chat", "name"),
        ("a/b", "chat", "name"),
        ("ok", "../../etc", "flows"),
        ("ok", "sub\\\\flow", "flows"),
        ("ok", "", "flows"),
        ("..", "chat", "name"),
    ] {
        let yaml = format!(
            "version: 1\nplan:\n  must_pass:\n    - name: \"{name}\"\n      archetypes: [mirroir-skills/a/b]\n      flows: [\"{flow}\"]\n      boot:\n        command: \"true\"\n"
        );
        match parse_mirroir_config("test", &yaml) {
            Err(RunnerError::Mirroir(MirroirError::UnsafePlanEntryPath { field: got, .. }))
                if got == field => {}
            other => {
                return Err(format!(
                    "{name}/{flow}: expected UnsafePlanEntryPath on {field}, got {other:?}"
                )
                .into());
            }
        }
    }
    Ok(())
}

#[test]
fn rejects_a_boot_timeout() -> TestResult {
    let yaml = r#"
version: 1
plan:
  must_pass:
    - name: one
      local: apps/one
      boot:
        command: "true"
        timeout_s: 30
"#;
    let Err(RunnerError::UnknownFields { keys, .. }) = parse_mirroir_config("test", yaml) else {
        return Err("a boot timeout_s is not part of the plan schema".into());
    };
    assert!(keys.iter().any(|k| k.contains("timeout_s")), "{keys:?}");
    Ok(())
}
