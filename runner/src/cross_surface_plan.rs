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
// ABOUTME: Plan-time check of a `cross_surface:` step's shape — its files, its captures, and the
// ABOUTME: blocks those captures read — so a misdeclared parity gate is refused before anything runs.

use std::collections::HashSet;

use crate::cross_surface_error::CrossSurfaceError;
use crate::error::Result;
use crate::parser::step::CrossSurfaceArgs;
use crate::parser::step_args::CaptureSurface;

/// Check a `cross_surface:` step's shape before anything runs.
///
/// `opened` answers whether the scenario opens a block for a surface, so a
/// capture from a surface nothing drives is refused at plan time rather than
/// after the run, where it would surface as a missing capture.
///
/// # Errors
///
/// * [`CrossSurfaceError::TooFewFiles`] when fewer than two files are listed.
/// * [`CrossSurfaceError::CaptureTargetNotListed`] when a capture writes a file
///   the step does not compare.
/// * [`CrossSurfaceError::DuplicateCaptureTarget`] when two captures write one file.
/// * [`CrossSurfaceError::WebCaptureWithoutSelector`] /
///   [`CrossSurfaceError::IosCaptureWithSelector`] when a capture's selector
///   does not fit its surface.
/// * [`CrossSurfaceError::CaptureWithoutBlock`] when no block runs the
///   captured surface.
pub fn validate_cross_surface(
    index: usize,
    args: &CrossSurfaceArgs,
    opened: impl Fn(CaptureSurface) -> bool,
) -> Result<()> {
    if args.response_files.len() < 2 {
        return Err(CrossSurfaceError::TooFewFiles {
            count: args.response_files.len(),
        }
        .into());
    }
    let mut targets = HashSet::with_capacity(args.captures.len());
    for capture in &args.captures {
        // A capture aimed outside the compared set leaves its text unread, and
        // the comparison silently falls back to whatever sits at the listed
        // path — a stale file passes.
        if !args.response_files.contains(&capture.to) {
            return Err(CrossSurfaceError::CaptureTargetNotListed {
                to: capture.to.clone(),
                response_files: args.response_files.clone(),
            }
            .into());
        }
        if !targets.insert(capture.to.as_str()) {
            return Err(CrossSurfaceError::DuplicateCaptureTarget {
                index,
                to: capture.to.clone(),
            }
            .into());
        }
        let has_selector = capture
            .selector
            .as_deref()
            .is_some_and(|s| !s.trim().is_empty());
        match capture.surface {
            CaptureSurface::Web if !has_selector => {
                return Err(CrossSurfaceError::WebCaptureWithoutSelector { index }.into());
            }
            CaptureSurface::Ios if capture.selector.is_some() => {
                return Err(CrossSurfaceError::IosCaptureWithSelector { index }.into());
            }
            CaptureSurface::Web | CaptureSurface::Ios => {}
        }
        if !opened(capture.surface) {
            return Err(CrossSurfaceError::CaptureWithoutBlock {
                index,
                surface: capture.surface,
            }
            .into());
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::result::Result as StdResult;

    use super::*;
    use crate::error::RunnerError;
    use crate::parser::drift_thresholds::UnitRatio;
    use crate::parser::step_args::CrossSurfaceCapture;

    type TestResult = StdResult<(), String>;

    fn capture(surface: CaptureSurface, selector: Option<&str>, to: &str) -> CrossSurfaceCapture {
        CrossSurfaceCapture {
            surface,
            selector: selector.map(str::to_owned),
            to: to.to_owned(),
        }
    }

    fn args(
        files: &[&str],
        captures: Vec<CrossSurfaceCapture>,
    ) -> StdResult<CrossSurfaceArgs, String> {
        Ok(CrossSurfaceArgs {
            response_files: files.iter().map(|f| (*f).to_owned()).collect(),
            min_similarity: UnitRatio::new(0.5).map_err(|e| e.to_string())?,
            captures,
        })
    }

    fn both_open(_: CaptureSurface) -> bool {
        true
    }

    fn validation_error(result: Result<()>) -> StdResult<CrossSurfaceError, String> {
        match result {
            Err(RunnerError::CrossSurface(error)) => Ok(error),
            other => Err(format!("expected a CrossSurface error, got {other:?}")),
        }
    }

    #[test]
    fn capture_target_outside_response_files_is_rejected() -> TestResult {
        // Typo: the capture writes `b.web.txt`, the step compares `b.txt`.
        let step = args(
            &["a.txt", "b.txt"],
            vec![capture(CaptureSurface::Web, Some("main"), "b.web.txt")],
        )?;
        match validation_error(validate_cross_surface(2, &step, both_open))? {
            CrossSurfaceError::CaptureTargetNotListed { to, .. } if to == "b.web.txt" => Ok(()),
            other => Err(format!("wrong error: {other}")),
        }
    }

    #[test]
    fn a_web_capture_needs_a_selector_and_an_ios_capture_takes_none() -> TestResult {
        let web = args(
            &["a.txt", "b.txt"],
            vec![capture(CaptureSurface::Web, None, "b.txt")],
        )?;
        match validation_error(validate_cross_surface(1, &web, both_open))? {
            CrossSurfaceError::WebCaptureWithoutSelector { index: 1 } => {}
            other => return Err(format!("wrong web error: {other}")),
        }
        let ios = args(
            &["a.txt", "b.txt"],
            vec![capture(CaptureSurface::Ios, Some("main"), "b.txt")],
        )?;
        match validation_error(validate_cross_surface(1, &ios, both_open))? {
            CrossSurfaceError::IosCaptureWithSelector { index: 1 } => Ok(()),
            other => Err(format!("wrong ios error: {other}")),
        }
    }

    #[test]
    fn two_captures_into_one_file_are_rejected() -> TestResult {
        let step = args(
            &["a.txt", "b.txt"],
            vec![
                capture(CaptureSurface::Web, Some("main"), "b.txt"),
                capture(CaptureSurface::Ios, None, "b.txt"),
            ],
        )?;
        match validation_error(validate_cross_surface(0, &step, both_open))? {
            CrossSurfaceError::DuplicateCaptureTarget { to, .. } if to == "b.txt" => Ok(()),
            other => Err(format!("wrong error: {other}")),
        }
    }

    /// A capture from a surface the scenario never opens is refused before the
    /// run, not discovered as a missing capture after it.
    #[test]
    fn a_capture_from_a_surface_with_no_block_is_rejected() -> TestResult {
        let step = args(
            &["a.txt", "b.txt"],
            vec![capture(CaptureSurface::Ios, None, "b.txt")],
        )?;
        let web_only = |surface: CaptureSurface| surface == CaptureSurface::Web;
        match validation_error(validate_cross_surface(3, &step, web_only))? {
            CrossSurfaceError::CaptureWithoutBlock {
                index: 3,
                surface: CaptureSurface::Ios,
            } => Ok(()),
            other => Err(format!("wrong error: {other}")),
        }
    }
}
