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
// ABOUTME: The wall-clock budget one `ios` block gets before its `mirroir-mcp test` child is killed.
// ABOUTME: The per-step allowance `step_budget::block_budget` multiplies, overridable by environment.

use std::ffi::OsString;
use std::time::Duration;

use crate::error::Result;
use crate::ios_error::IosError;
use crate::step_budget::DEFAULT_STEP_TIMEOUT_MS;

/// Environment variable overriding the per-step allowance, in whole seconds.
/// A slow device or a CI host that shares its CPU raises it; nothing else
/// about the budget changes.
pub const IOS_STEP_ALLOWANCE_ENV: &str = "MIRROIR_IOS_STEP_ALLOWANCE_S";

/// What one step of an `ios` block earns when no override is set: the same
/// ceiling a web step gets for one locator action or assertion
/// ([`DEFAULT_STEP_TIMEOUT_MS`]). It covers a step's input, mirroir-mcp's
/// settle delay, and the OCR pass that reads the screen back — twice
/// mirroir-mcp's own `wait_for` default of 15 s.
pub const DEFAULT_IOS_STEP_ALLOWANCE: Duration = Duration::from_millis(DEFAULT_STEP_TIMEOUT_MS);

/// The per-step allowance: `value` (from [`IOS_STEP_ALLOWANCE_ENV`]) when set,
/// else [`DEFAULT_IOS_STEP_ALLOWANCE`].
///
/// # Errors
///
/// [`IosError::InvalidStepAllowance`] when `value` is not a whole number of
/// seconds.
pub fn step_allowance(value: Option<OsString>) -> Result<Duration> {
    let Some(value) = value else {
        return Ok(DEFAULT_IOS_STEP_ALLOWANCE);
    };
    let text = value.to_string_lossy().into_owned();
    text.trim()
        .parse::<u64>()
        .map(Duration::from_secs)
        .map_err(|source| {
            IosError::InvalidStepAllowance {
                variable: IOS_STEP_ALLOWANCE_ENV,
                value: text,
                source,
            }
            .into()
        })
}

#[cfg(test)]
mod tests {
    use std::ffi::OsString;
    use std::result::Result as StdResult;
    use std::time::Duration;

    use super::{DEFAULT_IOS_STEP_ALLOWANCE, step_allowance};
    use crate::error::RunnerError;
    use crate::ios_error::IosError;

    type TestResult = StdResult<(), String>;

    #[test]
    fn the_allowance_defaults_and_takes_an_override() -> TestResult {
        assert_eq!(
            step_allowance(None).map_err(|e| e.to_string())?,
            DEFAULT_IOS_STEP_ALLOWANCE
        );
        assert_eq!(
            step_allowance(Some(OsString::from("90"))).map_err(|e| e.to_string())?,
            Duration::from_secs(90)
        );
        match step_allowance(Some(OsString::from("1m"))) {
            Err(RunnerError::Ios(IosError::InvalidStepAllowance { value, .. })) => {
                assert_eq!(value, "1m");
                Ok(())
            }
            other => Err(format!("expected InvalidStepAllowance, got {other:?}")),
        }
    }
}
