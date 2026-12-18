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
// ABOUTME: How long a block of steps may run: each step earns a per-step allowance or its own declared
// ABOUTME: ceiling. Shared by the ios block's process budget and the web block's Playwright test timeout.

use std::time::Duration;

use crate::parser::step::{MeasureSeconds, SkillStep};

/// Ceiling, in milliseconds, for a web locator action or assertion whose step
/// declares no `timeout_s` of its own. An `ios` block grants each of its steps
/// the same ceiling (`target::ios_budget`).
pub const DEFAULT_STEP_TIMEOUT_MS: u64 = 30_000;

/// Allowances a block earns beyond its steps: an `ios` block reads the final
/// screen once more after the last step, for the capture the runner always
/// requests; a web test opens the target URL before its first step and
/// attaches its captures after the last.
const CLOSING_ALLOWANCES: u32 = 1;

/// How long a block of `steps` may run before it is killed: an `ios` block's
/// `mirroir-mcp test`, or a web block's Playwright test.
///
/// Each step earns `allowance`, or its own declared ceiling when that is
/// longer — a `wait_for:` timeout, a `measure:` `max_seconds`. A `scroll_to:`
/// reads the screen once per attempt, so it earns one allowance per attempt,
/// and a `scene:` its `max_seconds` on top of one allowance. The block earns
/// [`CLOSING_ALLOWANCES`] more for the work around its steps.
#[must_use]
pub fn block_budget(steps: &[SkillStep], allowance: Duration) -> Duration {
    // Saturating throughout: an absurd override or `max_scrolls` caps the
    // budget at `Duration::MAX` instead of overflowing.
    steps.iter().map(|step| step_ceiling(step, allowance)).fold(
        allowance.saturating_mul(CLOSING_ALLOWANCES),
        Duration::saturating_add,
    )
}

/// What one step earns: its own declared ceiling, never less than `allowance`.
///
/// A `scene:` earns its `max_seconds` plus one allowance: mirroir-mcp stops
/// the scene inside its budget and still has to settle, read the frame back,
/// and write the evidence, so a killed block never takes the scene's report
/// and evidence with it.
fn step_ceiling(step: &SkillStep, allowance: Duration) -> Duration {
    if let SkillStep::Scene(args) = step {
        return Duration::from_secs(args.budget.seconds.get()).saturating_add(allowance);
    }
    let declared = match step {
        SkillStep::WaitFor(args) => args
            .timeout_s
            .map(|seconds| Duration::from_secs(u64::from(seconds))),
        SkillStep::Measure(args) => args.max_seconds.map(MeasureSeconds::duration),
        SkillStep::ScrollTo(args) => Some(allowance.saturating_mul(args.max_scrolls)),
        _ => None,
    };
    declared.map_or(allowance, |ceiling| ceiling.max(allowance))
}

#[cfg(test)]
mod tests {
    use std::result::Result as StdResult;
    use std::time::Duration;

    use serde_norway::Deserializer;
    use serde_norway::with::singleton_map_recursive;

    use super::block_budget;
    use crate::parser::scenario::Scenario;

    type TestResult = StdResult<(), String>;

    const ALLOWANCE: Duration = Duration::from_secs(10);

    fn budget(steps_yaml: &str) -> StdResult<Duration, String> {
        let yaml = format!("version: 1\nname: flow\nsteps:\n{steps_yaml}");
        let scenario: Scenario =
            singleton_map_recursive::deserialize(Deserializer::from_str(&yaml))
                .map_err(|e| format!("parse: {e}"))?;
        Ok(block_budget(&scenario.steps, ALLOWANCE))
    }

    /// Plain steps earn one allowance each, plus one for the final capture.
    #[test]
    fn each_step_earns_one_allowance_plus_the_final_capture() -> TestResult {
        let total = budget("  - launch: \"Clock\"\n  - tap: \"Alarmes\"\n  - home:\n")?;
        assert_eq!(total, ALLOWANCE * 4);
        Ok(())
    }

    /// A step that declares a longer ceiling of its own keeps it; a shorter
    /// one still earns the full allowance.
    #[test]
    fn a_declared_ceiling_longer_than_the_allowance_is_kept() -> TestResult {
        let total = budget(concat!(
            "  - wait_for: { label: \"Done\", timeout_s: 45 }\n",
            "  - wait_for: { label: \"Soon\", timeout_s: 2 }\n",
            "  - measure: { name: open, action: \"tap:A\", until: \"B\", max_seconds: 12.5 }\n",
        ))?;
        assert_eq!(
            total,
            Duration::from_secs(45) + ALLOWANCE + Duration::from_millis(12_500) + ALLOWANCE
        );
        Ok(())
    }

    /// `scroll_to:` reads the screen once per attempt.
    #[test]
    fn a_scroll_earns_one_allowance_per_attempt() -> TestResult {
        let total = budget("  - scroll_to: \"About\"\n")?;
        assert_eq!(total, ALLOWANCE * 10 + ALLOWANCE);
        Ok(())
    }

    /// A scene earns its whole `max_seconds` on top of one allowance, so the
    /// block outlives the scene's own budget and the report survives it.
    #[test]
    fn a_scene_earns_its_budget_plus_one_allowance() -> TestResult {
        let total = budget(
            "  - scene: { skill: s, budget: { max_frames: 3, max_tokens: 1000, max_seconds: 60 } }\n",
        )?;
        assert_eq!(total, Duration::from_secs(60) + ALLOWANCE + ALLOWANCE);
        Ok(())
    }

    /// An override as large as `u64` seconds caps the budget rather than
    /// overflowing the arithmetic.
    #[test]
    fn a_huge_allowance_saturates_instead_of_overflowing() -> TestResult {
        let yaml = "version: 1\nname: flow\nsteps:\n  - scroll_to: \"About\"\n  - tap: \"A\"\n";
        let scenario: Scenario = singleton_map_recursive::deserialize(Deserializer::from_str(yaml))
            .map_err(|e| format!("parse: {e}"))?;
        let huge = Duration::from_secs(u64::MAX);
        assert_eq!(block_budget(&scenario.steps, huge), Duration::MAX);
        Ok(())
    }
}
