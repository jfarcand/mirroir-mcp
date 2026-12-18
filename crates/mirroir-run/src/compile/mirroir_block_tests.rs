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
// ABOUTME: Tests for the ios block emitter: each step kind's line, the values the dialect refuses,
// ABOUTME: and the scenario name the skill header carries.

use std::path::Path;
use std::result::Result as StdResult;

use serde_norway::Deserializer;
use serde_norway::with::singleton_map_recursive;

use super::ios_block_yaml;
use crate::error::RunnerError;
use crate::ios_error::IosError;
use crate::parser::scenario::Scenario;

type TestResult = StdResult<(), String>;

const SCENARIO_DIR: &str = "/work/scenarios";

fn block(steps_yaml: &str) -> StdResult<Result<String, RunnerError>, String> {
    let yaml = format!("version: 1\nname: flow\nsteps:\n{steps_yaml}");
    let scenario: Scenario = singleton_map_recursive::deserialize(Deserializer::from_str(&yaml))
        .map_err(|e| format!("parse: {e}"))?;
    let len = scenario.steps.len();
    Ok(ios_block_yaml(
        &scenario.name,
        &scenario.steps,
        0..len,
        Path::new(SCENARIO_DIR),
    ))
}

/// Every step lands on one line, in the shape `SkillParser` reads.
#[test]
fn the_block_is_written_one_step_per_line() -> TestResult {
    let yaml = block(concat!(
            "  - target: { kind: ios, app: \"Clock\" }\n",
            "  - launch: \"Clock\"\n",
            "  - tap: \"Alarmes\"\n",
            "  - wait_for: { label: \"Aucune alarme\", timeout_s: 30 }\n",
            "  - press_key: { key: \"l\", modifiers: [command] }\n",
            "  - long_press: { label: \"Photo\", duration_ms: 800 }\n",
            "  - drag: { from: \"A\", to: \"B\" }\n",
            "  - measure: { name: open, action: \"tap:Alarmes\", until: \"Aucune alarme\", max_seconds: 5 }\n",
            "  - assert_visible: 'Say \"hi\"'\n",
            "  - home:\n",
            "  - scene: { skill: scene-frames-reach, budget: { max_frames: 6, max_tokens: 150000, max_seconds: 60 } }\n",
        ))?
        .map_err(|e| e.to_string())?;
    let expected = concat!(
        "version: 1\nname: \"flow\"\nsteps:\n",
        "  - target: { kind: ios, app: \"Clock\" }\n",
        "  - launch: \"Clock\"\n",
        "  - tap: \"Alarmes\"\n",
        "  - wait_for: \"Aucune alarme\" timeout: 30\n",
        "  - press_key: \"l\" modifiers: [\"command\"]\n",
        "  - long_press: \"Photo\" duration: 800\n",
        "  - drag: { from: \"A\", to: \"B\" }\n",
        "  - measure: { tap: \"Alarmes\", until: \"Aucune alarme\", max: 5, name: \"open\" }\n",
        "  - assert_visible: 'Say \"hi\"'\n",
        "  - home\n",
        "  - scene: { skill: \"scene-frames-reach\", max_frames: 6, max_tokens: 150000, max_seconds: 60 }\n",
    );
    assert_eq!(yaml, expected);
    Ok(())
}

fn refused(steps_yaml: &str) -> StdResult<String, String> {
    match block(steps_yaml)? {
        Err(RunnerError::Ios(IosError::NotExpressible { reason, .. })) => Ok(reason),
        other => Err(format!("expected NotExpressible, got {other:?}")),
    }
}

/// `scroll_to` in an ios block looks further down the page, as mirroir-mcp
/// does: the default direction crosses, written or not, and any other is
/// refused because the dialect cannot name it.
#[test]
fn scroll_to_crosses_only_toward_content_further_down() -> TestResult {
    for step in [
        "  - scroll_to: \"Privacy\"\n",
        "  - scroll_to: { label: \"Privacy\", direction: down }\n",
    ] {
        let yaml = block(step)?.map_err(|e| e.to_string())?;
        if !yaml.ends_with("  - scroll_to: \"Privacy\"\n") {
            return Err(format!("{step}: wrote {yaml}"));
        }
    }
    for step in [
        "  - scroll_to: { label: \"Privacy\", direction: up }\n",
        "  - scroll_to: { label: \"Privacy\", max_scrolls: 3 }\n",
    ] {
        let reason = refused(step)?;
        if !reason.contains("scrolls down") {
            return Err(format!("{step}: wrong reason {reason}"));
        }
    }
    Ok(())
}

/// A web-only option has no iOS meaning; dropping it would run a
/// different test than the file reads.
#[test]
fn web_only_options_are_refused_not_dropped() -> TestResult {
    for step in [
        "  - tap: { label: \"Go\", last: true }\n",
        "  - type: { text: \"hi\", into: \"Email\" }\n",
        "  - assert_visible: { label: \"Total\", contains: \"42\" }\n",
    ] {
        let reason = refused(step)?;
        if !reason.contains("web-only") {
            return Err(format!("{step}: wrong reason {reason}"));
        }
    }
    Ok(())
}

/// The plan refuses a `remember:` inside an `ios` block first; the writer
/// refuses it too, so no path emits a step mirroir-mcp cannot evaluate.
#[test]
fn an_ai_only_step_is_refused_not_written() -> TestResult {
    let reason = refused("  - remember: \"the list loaded\"\n")?;
    if !reason.contains("AI-only") {
        return Err(format!("wrong reason {reason}"));
    }
    Ok(())
}

#[test]
fn a_value_the_line_format_cannot_carry_is_refused() -> TestResult {
    refused("  - tap: \"both \\\" and '\"\n")?;
    refused("  - drag: { from: \"a, b\", to: \"c\" }\n")?;
    refused(
        "  - scene: { skill: \"a, b\", budget: { max_frames: 1, max_tokens: 1, max_seconds: 1 } }\n",
    )?;
    Ok(())
}

/// A decider rides the scene line double-quoted, its relative program
/// resolved against the scenario's directory and its arguments verbatim.
#[test]
fn a_scene_decider_is_resolved_and_double_quoted() -> TestResult {
    let budget = "budget: { max_frames: 1, max_tokens: 2, max_seconds: 3 }";
    for (decider, rendered) in [
        (
            "./tools/sf.sh --depth 12",
            "/work/scenarios/tools/sf.sh --depth 12",
        ),
        ("/opt/sf --multipv 1,2", "/opt/sf --multipv 1,2"),
        ("pick it's", "pick it's"),
    ] {
        let yaml = block(&format!(
            "  - scene: {{ skill: board, {budget}, decider: \"{decider}\" }}\n"
        ))?
        .map_err(|e| e.to_string())?;
        let expected = format!(
            "  - scene: {{ skill: \"board\", max_frames: 1, max_tokens: 2, max_seconds: 3, decider: \"{rendered}\" }}\n"
        );
        if !yaml.ends_with(&expected) {
            return Err(format!("{decider}: rendered\n{yaml}"));
        }
    }
    Ok(())
}

/// mirroir-mcp unescapes nothing inside a quoted value, so a `"` or `\`
/// in the decider is refused, never written.
#[test]
fn a_decider_the_quoted_value_cannot_carry_is_refused() -> TestResult {
    let budget = "budget: { max_frames: 1, max_tokens: 1, max_seconds: 1 }";
    for decider in [r#"'pick \"x\"'"#, r"'pick a\b'", r"'pick\'"] {
        let reason = refused(&format!(
            "  - scene: {{ skill: s, {budget}, decider: {decider} }}\n"
        ))?;
        if !reason.contains("backslash") {
            return Err(format!("{decider}: wrong reason {reason}"));
        }
    }
    Ok(())
}

#[test]
fn a_name_the_dialect_cannot_carry_is_refused_by_name() {
    let result = ios_block_yaml("say \"hi\" and 'bye'", &[], 0..0, Path::new("."));
    assert!(
        matches!(
            result,
            Err(RunnerError::Ios(IosError::NameNotExpressible { ref name, .. }))
                if name.contains("bye")
        ),
        "{result:?}"
    );
}
