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
// ABOUTME: Pins that `--validate` resolves an executor for the plan it builds, not just the plan's shape.
// ABOUTME: A scenario nothing here can run is refused by its real reason — the target kind, the host, or the missing browser.

//! Executor-resolution suite for `--validate`.
//!
//! `--validate` builds the execution plan a run would execute. A plan no
//! executor can take is not a valid scenario, so both shapes below are refused
//! at validate time, with the same verdict the run path reaches — the two must
//! never disagree about one file.

mod common;

use common::Sandbox;

/// An iOS scenario, as `generate_skill emit=true` writes one.
const IOS_SCENARIO: &str = concat!(
    "version: 1\n",
    "name: acme on ios\n",
    "steps:\n",
    "  - target:\n",
    "      kind: ios\n",
    "      app: \"Acme\"\n",
    "  - launch: \"Acme\"\n",
    "  - tap: \"Sign in\"\n",
    "  - assert_visible: \"Welcome\"\n",
);

/// On macOS an `ios` block has an executor — `mirroir-mcp test` — so validate
/// accepts it and names the block. Running it without mirroir-mcp installed
/// is an error naming the missing binary, never a pass.
#[cfg(target_os = "macos")]
#[test]
fn validate_accepts_an_ios_block_and_the_run_needs_mirroir_mcp() -> Result<(), String> {
    let sandbox = Sandbox::new()?;
    let scenario = sandbox.scenario("ios-target.yaml", IOS_SCENARIO)?;

    let validated = sandbox.run(&["--validate", &scenario])?;
    if validated.is_failure() {
        return Err(format!(
            "validate refused an ios block on macOS.\n{}",
            validated.output()
        ));
    }
    if !validated.output().contains("Some(0..4)") {
        return Err(format!(
            "validate did not plan the ios block\n{}",
            validated.output()
        ));
    }

    let run = sandbox.run(&["--run-scenario", &scenario])?;
    if !run.is_failure() || !run.output().contains("mirroir-mcp is not installed") {
        return Err(format!(
            "an ios block with no mirroir-mcp exited {:?}.\n{}",
            run.code,
            run.output()
        ));
    }
    Ok(())
}

/// Off macOS the iOS block cannot run: validate refuses it by name, and the
/// run path agrees.
#[cfg(not(target_os = "macos"))]
#[test]
fn validate_refuses_an_ios_block_off_macos() -> Result<(), String> {
    let sandbox = Sandbox::new()?;
    let scenario = sandbox.scenario("ios-target.yaml", IOS_SCENARIO)?;
    for mode in ["--validate", "--run-scenario"] {
        let run = sandbox.run(&[mode, &scenario])?;
        if !run.is_failure() || !run.output().contains("macOS host") {
            return Err(format!(
                "{mode} did not refuse the ios block by host.\n{}",
                run.output()
            ));
        }
    }
    Ok(())
}

/// A `macos` window is driven by `mirroir-mcp test` directly; mirroir-run
/// opens no block for it, and says so by name rather than blaming contiguity.
#[test]
fn validate_rejects_a_target_kind_with_no_executor() -> Result<(), String> {
    let sandbox = Sandbox::new()?;
    let scenario = sandbox.scenario(
        "macos-target.yaml",
        "version: 1\nname: window\nsteps:\n  - target: { kind: macos }\n  - tap: \"Build\"\n",
    )?;
    let validated = sandbox.run(&["--validate", &scenario])?;
    let output = validated.output();
    if !validated.is_failure() || !output.contains("kind: macos") || output.contains("splits its") {
        return Err(format!(
            "validate did not refuse the macos target by kind.\n{output}"
        ));
    }
    let run = sandbox.run(&["--run-scenario", &scenario])?;
    if !run.is_failure() {
        return Err(format!(
            "the macos target exited {:?} on --run-scenario.\n{}",
            run.code,
            run.output()
        ));
    }
    Ok(())
}

/// Web steps compile to a Playwright invocation, which needs a browser to open.
/// A scenario that declares no `target:` at all still plans a web block, and
/// validating it as if it could run is the same lie as accepting a target kind
/// nothing executes.
#[test]
fn validate_rejects_a_web_block_with_no_web_target() -> Result<(), String> {
    let sandbox = Sandbox::new()?;
    let scenario = sandbox.scenario(
        "no-target.yaml",
        concat!(
            "version: 1\n",
            "name: acme with no declared surface\n",
            "steps:\n",
            "  - tap: \"Sign in\"\n",
            "  - assert_visible: \"Welcome\"\n",
        ),
    )?;

    let validated = sandbox.run(&["--validate", &scenario])?;
    if !validated.is_failure() {
        return Err(format!(
            "validate accepted a web block with no browser (exit {:?}).\n{}",
            validated.code,
            validated.output()
        ));
    }
    let output = validated.output();
    for fragment in ["target: { kind: web", "tap"] {
        if !output.contains(fragment) {
            return Err(format!(
                "the validate failure did not name `{fragment}`\n{output}"
            ));
        }
    }

    // The run path refuses the same file — validate and run agree on it.
    let run = sandbox.run(&["--run-scenario", &scenario])?;
    if !run.is_failure() {
        return Err(format!(
            "the browserless web block exited {:?} on --run-scenario.\n{}",
            run.code,
            run.output()
        ));
    }
    Ok(())
}

/// A scenario that opens on the browser and then names the phone plans two
/// blocks. The failure this pins is the phone's `tap:` compiling into the
/// browser's spec, where Playwright would happily click whatever label it is
/// handed: the emitted spec must carry the web block only.
#[cfg(target_os = "macos")]
#[test]
fn a_web_block_then_an_ios_block_never_compiles_the_phone_into_the_browser() -> Result<(), String> {
    let sandbox = Sandbox::new()?;
    let scenario = sandbox.scenario(
        "web-then-ios.yaml",
        concat!(
            "version: 1\n",
            "name: web then ios\n",
            "steps:\n",
            "  - target:\n",
            "      kind: web\n",
            "      url: \"http://127.0.0.1:9/\"\n",
            "  - assert_visible: \"Dashboard\"\n",
            "  - target:\n",
            "      kind: ios\n",
            "      app: \"Acme\"\n",
            "  - tap: \"Sign in\"\n",
        ),
    )?;

    let validated = sandbox.run(&["--validate", &scenario])?;
    let output = validated.output();
    if validated.is_failure() || !output.contains("Some(0..2)") || !output.contains("Some(2..4)") {
        return Err(format!("validate did not plan both blocks\n{output}"));
    }

    let emitted = sandbox.run(&["--emit", "playwright", &scenario])?;
    if emitted.is_failure() {
        return Err(format!(
            "`--emit playwright` refused a valid two-block scenario\n{}",
            emitted.output()
        ));
    }
    let spec = sandbox.emitted_spec("web-then-ios")?;
    if spec.contains("\"Sign in\"") || !spec.contains("\"Dashboard\"") {
        return Err(format!(
            "the phone's tap compiled into the browser spec\n{spec}"
        ));
    }
    Ok(())
}

/// The emitter's shape with its `launch:` moved above the `target:`: the step
/// has no `ios` block to carry it, so it would drive nothing. `--validate`
/// refuses it naming the step, on every host — the refusal is the plan's, not
/// the executor's.
#[test]
fn validate_rejects_a_launch_outside_the_ios_block() -> Result<(), String> {
    let sandbox = Sandbox::new()?;
    let scenario = sandbox.scenario(
        "launch-first.yaml",
        &IOS_SCENARIO
            .replacen("  - launch: \"Acme\"\n", "", 1)
            .replacen("steps:\n", "steps:\n  - launch: \"Acme\"\n", 1),
    )?;
    let validated = sandbox.run(&["--validate", &scenario])?;
    let output = validated.output();
    if !validated.is_failure() || !output.contains("step 0 (`launch`) drives an iPhone") {
        return Err(format!(
            "validate did not refuse the launch outside the ios block (exit {:?}).\n{output}",
            validated.code
        ));
    }
    Ok(())
}

/// A captured run is plain text: the log lines a script greps carry no ANSI
/// escape, whatever the log level.
#[test]
fn piped_output_carries_no_escape_codes() -> Result<(), String> {
    let sandbox = Sandbox::new()?;
    let scenario = sandbox.scenario("ios-target.yaml", IOS_SCENARIO)?;

    let run = sandbox.run_with_env(&["--validate", &scenario], &[("RUST_LOG", "debug")])?;
    let output = run.output();
    if output.is_empty() {
        return Err("the run printed nothing, so the check proves nothing".to_owned());
    }
    if output.contains('\u{1b}') {
        return Err(format!("piped output carries an escape code\n{output:?}"));
    }
    Ok(())
}

/// Logs go to stderr, so stdout stays free for a command's result: a refused
/// scenario's error and the startup line never reach stdout.
#[test]
fn logs_are_written_to_stderr_not_stdout() -> Result<(), String> {
    let sandbox = Sandbox::new()?;
    let scenario = sandbox.scenario("bad.yaml", "version: 1\nname: [unclosed\n")?;
    let run = sandbox.run(&["--validate", &scenario])?;
    if !run.is_failure() || !run.stdout.is_empty() {
        return Err(format!(
            "expected a failure with an empty stdout, got {:?}\nstdout: {}",
            run.code, run.stdout
        ));
    }
    if !run.stderr.contains("mirroir-run failed") || !run.stderr.contains("error.sources") {
        return Err(format!(
            "stderr does not carry the failure and its cause:\n{}",
            run.stderr
        ));
    }
    Ok(())
}
