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
// ABOUTME: The scenario tier a run drives — `--scenarios` on the command line, `default_set:` in mirroir.yaml —
// ABOUTME: and the wording an error uses to name the tiers that do hold work.

use clap::ValueEnum;
use serde::Deserialize;

/// Which tier of scenarios to drive: of a `SAMPLE.md`'s session block, and
/// of a `.mirroir/` plan. `--scenarios` spells it in kebab case, a
/// `mirroir.yaml` `default_set:` in snake case.
#[derive(Copy, Clone, Debug, PartialEq, Eq, ValueEnum, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ScenarioSet {
    /// `session.scenarios.must_pass` — these must pass for the sample to be considered green.
    MustPass,
    /// `session.scenarios.nice_to_pass` — informational; FAIL doesn't block the sample.
    NiceToPass,
    /// Both `must_pass` and `nice_to_pass`.
    All,
}

impl ScenarioSet {
    /// The `mirroir.yaml` / `SAMPLE.md` spelling of the set, for error and
    /// report messages.
    #[must_use]
    pub const fn label(self) -> &'static str {
        match self {
            Self::MustPass => "must_pass",
            Self::NiceToPass => "nice_to_pass",
            Self::All => "all",
        }
    }

    /// True when `self` covers the `nice_to_pass` tier as well — of a
    /// `SAMPLE.md`'s scenarios, and of a `.mirroir/` plan's entries.
    ///
    /// `NiceToPass` covers both tiers of a plan on purpose: the set narrows
    /// which scenarios inside each sample run, and a `must_pass` plan entry
    /// can still declare `nice_to_pass` scenarios of its own.
    #[must_use]
    pub const fn includes_nice_to_pass(self) -> bool {
        matches!(self, Self::NiceToPass | Self::All)
    }
}

/// The non-empty tiers, as an error names them: `must_pass, nice_to_pass`.
#[must_use]
pub fn populated_tiers(must_pass: bool, nice_to_pass: bool) -> String {
    let mut populated: Vec<&str> = Vec::with_capacity(2);
    if must_pass {
        populated.push(ScenarioSet::MustPass.label());
    }
    if nice_to_pass {
        populated.push(ScenarioSet::NiceToPass.label());
    }
    populated.join(", ")
}

#[cfg(test)]
mod tests {
    use serde_norway::from_str;

    use super::{ScenarioSet, populated_tiers};

    #[test]
    fn a_yaml_default_set_reads_in_snake_case() -> Result<(), serde_norway::Error> {
        assert_eq!(
            from_str::<ScenarioSet>("nice_to_pass")?,
            ScenarioSet::NiceToPass
        );
        assert_eq!(from_str::<ScenarioSet>("all")?, ScenarioSet::All);
        Ok(())
    }

    #[test]
    fn populated_tiers_names_only_the_non_empty_ones() {
        assert_eq!(populated_tiers(true, false), "must_pass");
        assert_eq!(populated_tiers(true, true), "must_pass, nice_to_pass");
    }
}
