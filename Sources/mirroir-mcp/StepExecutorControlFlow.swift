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
// ABOUTME: Runs the structured condition, repeat and expect_change steps: read the screen, run one action, check it.
// ABOUTME: Each action passes the caller's action guard and the executor's own checks, the same path as a top-level step.

import Foundation

extension StepExecutor {

    // MARK: - condition

    /// Run `action` when `check` holds on the screen read now. A check that
    /// does not hold passes the step without running the action.
    func executeCondition(check: ScreenCheck, action: SkillStep, stepIndex: Int,
                          skillName: String, startTime: CFAbsoluteTime) -> StepResult {
        let step = SkillStep.condition(check: check, then: action)
        guard let screen = describer.describe() else {
            return StepResult(step: step, status: .failed, message: captureFailureMessage(),
                              durationSeconds: elapsed(startTime))
        }
        guard check.holds(in: screen.elements) else {
            return StepResult(step: step, status: .passed,
                              message: "\(check.displayName) did not hold: \(action.displayName) not run",
                              durationSeconds: elapsed(startTime))
        }
        let result = runAction(action, stepIndex: stepIndex, skillName: skillName)
        if result.status.isFailure {
            return StepResult(step: step, status: .failed,
                              message: "\(check.displayName) held, then \(action.displayName) failed: "
                                + (result.message ?? "no reason given"),
                              durationSeconds: elapsed(startTime))
        }
        return StepResult(step: step, status: .passed,
                          message: "\(check.displayName) held: ran \(action.displayName)",
                          durationSeconds: elapsed(startTime))
    }

    // MARK: - repeat

    /// Run `body` until `check` holds, reading the screen before each run.
    /// Fails when the check still does not hold after `maxIterations` runs,
    /// when a run fails, or when the call is cancelled between runs.
    func executeRepeat(check: ScreenCheck, maxIterations: Int, body: SkillStep, stepIndex: Int,
                       skillName: String, startTime: CFAbsoluteTime) -> StepResult {
        let step = SkillStep.repeatUntil(check: check, maxIterations: maxIterations, body: body)
        var runs = 0
        while true {
            // A pause during the loop would make the check read the overlay.
            if let refusal = pauseRefusal(before: body) {
                return StepResult(step: step, status: .failed, message: refusal,
                                  durationSeconds: elapsed(startTime))
            }
            guard let screen = describer.describe() else {
                return StepResult(step: step, status: .failed, message: captureFailureMessage(),
                                  durationSeconds: elapsed(startTime))
            }
            if check.holds(in: screen.elements) {
                return StepResult(step: step, status: .passed,
                                  message: "\(check.displayName) after \(runs) run(s) of \(body.displayName)",
                                  durationSeconds: elapsed(startTime))
            }
            if runs == maxIterations {
                return StepResult(step: step, status: .failed,
                                  message: "\(check.displayName) still did not hold after \(runs) "
                                    + "run(s) of \(body.displayName)",
                                  durationSeconds: elapsed(startTime))
            }
            if call.isCancelled {
                return StepResult(step: step, status: .failed, message: Self.cancelledMessage,
                                  durationSeconds: elapsed(startTime))
            }
            let result = runAction(body, stepIndex: stepIndex, skillName: skillName)
            runs += 1
            if result.status.isFailure {
                return StepResult(step: step, status: .failed,
                                  message: "run \(runs) of \(body.displayName) failed: "
                                    + (result.message ?? "no reason given"),
                                  durationSeconds: elapsed(startTime))
            }
        }
    }

    // MARK: - expect_change

    /// Read the screen, run `action`, then wait until the screen is no longer
    /// the one read before it (`ScreenChangeWait`), for at most the wait_for
    /// timeout. A screen that cannot be read first fails the step before the
    /// action is sent, and a failed action fails it without the wait.
    func executeExpectChange(action: SkillStep, stepIndex: Int,
                             skillName: String, startTime: CFAbsoluteTime) -> StepResult {
        let step = SkillStep.expectChange(action: action)
        // The baseline and the wait use one reader: another one (icon detection on
        // top of OCR) reads the same screen differently and would pass as a change.
        guard let baseline = ocrDescriber.describe(settleTimeoutUs: 0) else {
            return StepResult(step: step, status: .failed,
                              message: captureFailureMessage() + " \(action.displayName) was not sent.",
                              durationSeconds: elapsed(startTime))
        }
        let result = runAction(action, stepIndex: stepIndex, skillName: skillName)
        if result.status.isFailure {
            return StepResult(step: step, status: .failed,
                              message: "\(action.displayName) failed: " + (result.message ?? "no reason given"),
                              durationSeconds: elapsed(startTime))
        }
        let outcome = ScreenChangeWait.run(
            from: baseline.elements, timeoutSeconds: config.waitForTimeoutSeconds,
            describer: ocrDescriber, isCancelled: { call.isCancelled })
        // The run's report ends with the screen as it is; the step names only the outcome.
        let sentence = outcome.text.range(of: ActionExpectation.screenNowMarker)
            .map { String(outcome.text[..<$0.lowerBound]) } ?? outcome.text
        return StepResult(step: step, status: outcome.changed ? .passed : .failed,
                          message: "ran \(action.displayName); \(sentence)",
                          durationSeconds: elapsed(startTime))
    }

    /// Run one action of a condition, repeat, expect_change or measure: the caller's guard
    /// first, then the same `execute` a top-level step goes through.
    func runAction(_ action: SkillStep, stepIndex: Int, skillName: String) -> StepResult {
        if let stopped = actionGuard?(action) { return stopped }
        return execute(step: action, stepIndex: stepIndex, skillName: skillName)
    }
}
