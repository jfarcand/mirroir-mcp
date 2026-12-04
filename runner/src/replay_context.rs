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
// ABOUTME: What a replay runs inside — the sample it belongs to and the roots it reads — and the
// ABOUTME: `spawn: { from: SAMPLE.md }` resolution against that sample's boot block.

use std::path::Path;

use crate::error::{Result, RunnerError};
use crate::oracle::baseline::BaselineMode;
use crate::parser::sample::SampleManifest;
use crate::parser::step::SpawnArgs;
use crate::target::process_error::ProcessError;

/// Identifier used for the shared subprocess in `boot_once: true` sample
/// runs. Scenarios authored with `spawn: { from: SAMPLE.md, id: ... }` are
/// expected to use this same id so the spawn becomes an idempotent no-op.
pub const SESSION_BOOT_ID: &str = "session";

/// Bundle of the SAMPLE.md manifest + the directory it was loaded from.
///
/// Carried by [`crate::replay::run_scenario_with_context`] when running a
/// sample-driven replay so `from: SAMPLE.md` on a `spawn:` step can fill in
/// defaults.
#[derive(Debug, Clone, Copy)]
pub struct SampleContext<'a> {
    /// Directory `SAMPLE.md` lives in. `cwd:` overrides resolve relative to this.
    pub sample_dir: &'a Path,
    /// Parsed manifest.
    pub manifest: &'a SampleManifest,
}

/// Where a replay looks for the artifacts it is not handed inline — the
/// `mirroir-skills` checkout named by `--skills` / `MIRROIR_SKILLS`, which
/// supplies the global `drift-defaults.yaml` layer — and what it does with the
/// baselines it finds.
#[derive(Debug, Clone, Copy, Default)]
pub struct ReplayRoots<'a> {
    /// The `mirroir-skills` checkout, when the invocation named one. Supplies
    /// the global `drift-defaults.yaml` layer, and is handed to every
    /// `mirroir-mcp test` block as `MIRROIR_SKILLS`.
    pub skills: Option<&'a Path>,
    /// Compare against the recorded baselines, or re-record them from what
    /// this run observes. `mirroir-run accept` is the only caller that passes
    /// [`BaselineMode::Accept`].
    pub baselines: BaselineMode,
}

/// Apply manifest defaults to a `spawn:` step that wrote `from: SAMPLE.md`.
///
/// Inline values on the step always win — the manifest only fills fields the
/// scenario left blank. The env map merges with inline overrides taking
/// precedence per-key.
///
/// # Errors
///
/// [`ProcessError::SpawnFromSampleNoContext`] when `from: SAMPLE.md` is set
/// without a sample context (e.g. `--run-scenario` on a scenario authored for
/// sample mode).
pub fn resolve_spawn_args(
    args: &SpawnArgs,
    context: Option<&SampleContext<'_>>,
) -> Result<SpawnArgs> {
    if args.from.as_deref() != Some("SAMPLE.md") {
        return Ok(args.clone());
    }
    let Some(ctx) = context else {
        return Err(RunnerError::from(ProcessError::SpawnFromSampleNoContext {
            id: args.id.clone(),
        }));
    };
    let boot = &ctx.manifest.session.boot;
    let mut resolved = args.clone();

    if resolved.command.is_none() {
        resolved.command = Some(boot.command.clone());
    }
    if resolved.cwd.is_none()
        && let Some(rel) = &boot.cwd
    {
        let abs = ctx.sample_dir.join(rel);
        resolved.cwd = Some(abs.display().to_string());
    }
    for (k, v) in &boot.env {
        resolved.env.entry(k.clone()).or_insert_with(|| v.clone());
    }
    Ok(resolved)
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;
    use std::error::Error as StdError;
    use std::path::PathBuf;
    use std::result::Result as StdResult;

    use super::*;
    use crate::parser::sample::{Boot, Scenarios, Session};
    use crate::parser::version::ArtifactKind;

    type TestResult = StdResult<(), Box<dyn StdError>>;

    fn manifest_with_boot(boot: Boot) -> SampleManifest {
        SampleManifest {
            version: ArtifactKind::Sample.current(),
            name: None,
            description: None,
            session: Session {
                boot,
                scenarios: Scenarios {
                    must_pass: Vec::new(),
                    nice_to_pass: Vec::new(),
                },
                boot_once: false,
                boot_ready_port: None,
                boot_ready_timeout_s: None,
            },
        }
    }

    fn spawn_args(id: &str) -> SpawnArgs {
        SpawnArgs {
            id: id.to_owned(),
            from: None,
            command: None,
            cwd: None,
            env: HashMap::new(),
            timeout_s: None,
            expect_exit: None,
            capture_stdout: None,
        }
    }

    #[test]
    fn resolve_spawn_passthrough_when_from_is_not_sample_md() -> TestResult {
        let mut args = spawn_args("server");
        args.command = Some("./bin/server --port 8080".to_owned());
        let resolved = resolve_spawn_args(&args, None)?;
        assert_eq!(
            resolved.command.as_deref(),
            Some("./bin/server --port 8080")
        );
        Ok(())
    }

    #[test]
    fn resolve_spawn_errors_when_sample_md_without_context() -> TestResult {
        let mut args = spawn_args("server");
        args.from = Some("SAMPLE.md".to_owned());
        let res = resolve_spawn_args(&args, None);
        let Err(RunnerError::Process(ProcessError::SpawnFromSampleNoContext { id })) = res else {
            return Err(format!("expected SpawnFromSampleNoContext, got {res:?}").into());
        };
        if id != "server" {
            return Err(format!("wrong id `{id}`").into());
        }
        Ok(())
    }

    #[test]
    fn resolve_spawn_fills_command_and_cwd_from_manifest() -> TestResult {
        let mut env_map = HashMap::new();
        env_map.insert("SPRING_PROFILES_ACTIVE".to_owned(), "ci".to_owned());
        let manifest = manifest_with_boot(Boot {
            command: "java -jar target/foo.jar".to_owned(),
            cwd: Some("subdir".to_owned()),
            env: env_map,
        });
        let sample_dir = PathBuf::from("/samples/foo");
        let context = SampleContext {
            sample_dir: &sample_dir,
            manifest: &manifest,
        };
        let mut args = spawn_args("server");
        args.from = Some("SAMPLE.md".to_owned());

        let resolved = resolve_spawn_args(&args, Some(&context))?;
        assert_eq!(
            resolved.command.as_deref(),
            Some("java -jar target/foo.jar")
        );
        assert_eq!(resolved.cwd.as_deref(), Some("/samples/foo/subdir"));
        assert_eq!(
            resolved.env.get("SPRING_PROFILES_ACTIVE"),
            Some(&"ci".to_owned())
        );
        Ok(())
    }

    #[test]
    fn resolve_spawn_inline_command_wins_over_manifest() -> TestResult {
        let manifest = manifest_with_boot(Boot {
            command: "java -jar target/foo.jar".to_owned(),
            cwd: None,
            env: HashMap::new(),
        });
        let sample_dir = PathBuf::from("/samples/foo");
        let context = SampleContext {
            sample_dir: &sample_dir,
            manifest: &manifest,
        };
        let mut args = spawn_args("server");
        args.from = Some("SAMPLE.md".to_owned());
        args.command = Some("./bin/override --debug".to_owned());
        args.env
            .insert("SPRING_PROFILES_ACTIVE".to_owned(), "dev".to_owned());

        let resolved = resolve_spawn_args(&args, Some(&context))?;
        assert_eq!(resolved.command.as_deref(), Some("./bin/override --debug"));
        assert_eq!(
            resolved.env.get("SPRING_PROFILES_ACTIVE"),
            Some(&"dev".to_owned())
        );
        Ok(())
    }
}
