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
// ABOUTME: Which scenarios of a `SAMPLE.md` a run drives — the selection a `ScenarioSet` names.
// ABOUTME: The selection itself refuses to hand back an empty list, so no caller can replay nothing and call it a pass.

use std::path::{Path, PathBuf};

use crate::error::{Result, RunnerError};
use crate::parser::sample::SampleManifest;
use crate::parser::scenario_set::{ScenarioSet, populated_tiers};

/// Build the ordered list of scenario paths the user asked for: the scenario
/// list `set` names in `manifest`, in declaration order.
///
/// A set that names no scenario at all is refused rather than returned as an
/// empty list. A sample whose scenarios all sit in a tier the set leaves out
/// replays nothing, and a run that replayed nothing is not a pass — the same
/// refusal [`crate::mirroir::run_selection::ensure_selection_runs_something`]
/// makes one layer up, over the plan's own tiers.
///
/// # Errors
///
/// * [`RunnerError::SampleSetMatchedNothing`] when the manifest declares
///   scenarios, all of them in tiers `set` leaves out. The invocation is at
///   fault: naming a set that covers those tiers runs them.
/// * [`RunnerError::SampleDeclaresNoScenarios`] when the manifest declares no
///   scenario in any tier. No set can rescue that; the `SAMPLE.md` itself
///   declares no work.
pub fn select_scenarios(
    sample_dir: &Path,
    manifest: &SampleManifest,
    set: ScenarioSet,
) -> Result<Vec<PathBuf>> {
    let scenarios = &manifest.session.scenarios;
    let selected = match set {
        ScenarioSet::MustPass => scenarios.must_pass.clone(),
        ScenarioSet::NiceToPass => scenarios.nice_to_pass.clone(),
        ScenarioSet::All => {
            let mut combined = scenarios.must_pass.clone();
            combined.extend(scenarios.nice_to_pass.iter().cloned());
            combined
        }
    };
    if !selected.is_empty() {
        return Ok(selected);
    }

    let total = scenarios.must_pass.len() + scenarios.nice_to_pass.len();
    if total == 0 {
        return Err(RunnerError::SampleDeclaresNoScenarios {
            sample_dir: sample_dir.to_path_buf(),
        });
    }
    Err(RunnerError::SampleSetMatchedNothing {
        sample_dir: sample_dir.to_path_buf(),
        selected: set.label().to_owned(),
        total,
        populated: populated_tiers(
            !scenarios.must_pass.is_empty(),
            !scenarios.nice_to_pass.is_empty(),
        ),
    })
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;
    use std::path::{Path, PathBuf};

    use super::{ScenarioSet, select_scenarios};
    use crate::error::RunnerError;
    use crate::parser::sample::{Boot, SampleManifest, Scenarios, Session};
    use crate::parser::version::ArtifactKind;

    fn manifest(must_pass: &[&str], nice_to_pass: &[&str]) -> SampleManifest {
        SampleManifest {
            version: ArtifactKind::Sample.current(),
            name: None,
            description: None,
            session: Session {
                boot: Boot {
                    command: String::new(),
                    cwd: None,
                    env: HashMap::new(),
                },
                scenarios: Scenarios {
                    must_pass: must_pass.iter().map(PathBuf::from).collect(),
                    nice_to_pass: nice_to_pass.iter().map(PathBuf::from).collect(),
                },
                boot_once: false,
                boot_ready_port: None,
                boot_ready_timeout_s: None,
            },
        }
    }

    fn sample_dir() -> &'static Path {
        Path::new("/repo/.mirroir/samples/demo")
    }

    #[test]
    fn select_scenarios_all_concatenates_in_order() -> Result<(), RunnerError> {
        let manifest = manifest(&["a.yaml", "b.yaml"], &["c.yaml"]);
        let all = select_scenarios(sample_dir(), &manifest, ScenarioSet::All)?;
        assert_eq!(
            all,
            vec![
                PathBuf::from("a.yaml"),
                PathBuf::from("b.yaml"),
                PathBuf::from("c.yaml"),
            ]
        );
        let must = select_scenarios(sample_dir(), &manifest, ScenarioSet::MustPass)?;
        assert_eq!(must, vec![PathBuf::from("a.yaml"), PathBuf::from("b.yaml")]);
        let nice = select_scenarios(sample_dir(), &manifest, ScenarioSet::NiceToPass)?;
        assert_eq!(nice, vec![PathBuf::from("c.yaml")]);
        Ok(())
    }

    /// The shape the plan-level refusal's own remedy walks a user into: a set
    /// that covers no tier this `SAMPLE.md` populates. Selecting nothing is a
    /// refusal, not a sample that passed.
    #[test]
    fn a_set_covering_no_populated_tier_is_refused() -> Result<(), String> {
        let manifest = manifest(&["a.yaml"], &[]);
        let res = select_scenarios(sample_dir(), &manifest, ScenarioSet::NiceToPass);
        let Err(RunnerError::SampleSetMatchedNothing {
            sample_dir: dir,
            selected,
            total,
            populated,
        }) = res
        else {
            return Err(format!("expected SampleSetMatchedNothing, got {res:?}"));
        };
        if dir != sample_dir()
            || selected != "nice_to_pass"
            || total != 1
            || populated != "must_pass"
        {
            return Err(format!(
                "the refusal misdescribes the sample: dir={} selected={selected} total={total} populated={populated}",
                dir.display()
            ));
        }
        Ok(())
    }

    /// A `SAMPLE.md` with no scenario in any tier is the manifest's fault, not
    /// the invocation's — no set can make it replay something.
    #[test]
    fn a_manifest_with_no_scenarios_anywhere_is_a_manifest_error() {
        let manifest = manifest(&[], &[]);
        let res = select_scenarios(sample_dir(), &manifest, ScenarioSet::All);
        assert!(
            matches!(res, Err(RunnerError::SampleDeclaresNoScenarios { .. })),
            "a manifest declaring no scenarios must be SampleDeclaresNoScenarios, got {res:?}"
        );
    }
}
