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
// ABOUTME: The optional `expect` / `expect_change` of tap, swipe and press_key: what must follow the action.
// ABOUTME: Text is checked like run_steps' wait_for; a change is checked against a read taken before the action.

import Foundation
import HelperLib

/// What an action must lead to: named text, waited for the way a `wait_for`
/// step is, or any change of the screen, for when the next text is unknown.
struct ActionExpectation: Equatable {
    /// What must show after the action.
    enum Target: Equatable {
        /// This text must show.
        case text(String)
        /// The screen must stop being the screen `baseline` shows, the read
        /// taken just before the action (`ScreenChangeWait`).
        case change(baseline: [TapPoint])
    }

    let target: Target
    let timeoutSeconds: Int?

    /// The step that checks a text expectation; nil for a change, which no step names.
    var textStep: SkillStep? {
        guard case .text(let text) = target else { return nil }
        return .waitFor(label: text, timeoutSeconds: timeoutSeconds)
    }

    static let properties: [String: JSONValue] = [
        "expect": .object([
            "type": .string("string"),
            "description": .string(
                "Text that must show on the screen after the action, waited for like a wait_for "
                + "step. The call fails when it never shows, so no describe_screen is needed to "
                + "check that the action worked."),
        ]),
        "expect_change": .object([
            "type": .string("boolean"),
            "description": .string(
                "true: the action must lead to another screen, for when the text it leads to is "
                + "unknown. The screen is read just before the action and again until it is no "
                + "longer the same screen (the clock, counters, badges and a few words OCR reads "
                + "differently do not count, so a word changing in place is not seen: use expect "
                + "for that); the call fails when it never does. Not with expect."),
        ]),
        "expect_timeout": .object([
            "type": .string("integer"),
            "description": .string(
                "With expect or expect_change, the most seconds to wait (default: the "
                + "waitForTimeoutSeconds setting)"),
        ]),
    ]

    /// The expectation in `args`: none, one, or why the arguments do not make one.
    /// Read before the action, so a bad argument never leaves the action
    /// half-checked; for `expect_change`, `readScreen` takes the read the screen
    /// must change from, and a screen it cannot read refuses the call before
    /// anything is sent.
    static func parse(
        _ args: [String: JSONValue], readScreen: () -> [TapPoint]? = { nil }
    ) -> Result<ActionExpectation?, ExpectationRefusal> {
        let timeoutValue = args["expect_timeout"]
        var timeout: Int?
        if let timeoutValue {
            guard args["expect"] != nil || args["expect_change"] != nil else {
                return .failure(ExpectationRefusal(
                    message: "expect_timeout applies only with expect or expect_change"))
            }
            guard let seconds = timeoutValue.asInt(), seconds >= 1 else {
                return .failure(ExpectationRefusal(message: "expect_timeout must be a whole number of seconds, at least 1"))
            }
            timeout = seconds
        }
        if let changeValue = args["expect_change"] {
            guard case .bool(let wanted) = changeValue else {
                return .failure(ExpectationRefusal(message: "expect_change must be true or false"))
            }
            guard args["expect"] == nil else {
                return .failure(ExpectationRefusal(
                    message: "give expect or expect_change, not both: expect already waits for the screen to change to that text"))
            }
            guard wanted else {
                return timeout == nil ? .success(nil) : .failure(ExpectationRefusal(
                    message: "expect_timeout applies only with expect or expect_change"))
            }
            guard let baseline = readScreen() else {
                return .failure(ExpectationRefusal(
                    message: "The screen could not be read before the action, so a change could "
                        + "not be checked; nothing was sent. Run describe_screen, then retry"))
            }
            return .success(ActionExpectation(target: .change(baseline: baseline), timeoutSeconds: timeout))
        }
        guard let value = args["expect"] else { return .success(nil) }
        guard let text = value.asString()?.trimmingCharacters(in: .whitespaces), !text.isEmpty else {
            return .failure(ExpectationRefusal(message: "expect must be the text to wait for, not empty"))
        }
        return .success(ActionExpectation(target: .text(text), timeoutSeconds: timeout))
    }

    /// The expectation in `args` for an action on `ctx`, whose screen is read
    /// as it is (no settle wait) when `expect_change` needs a baseline.
    static func parse(_ args: [String: JSONValue], ctx: TargetContext)
        -> Result<ActionExpectation?, ExpectationRefusal> {
        parse(args, readScreen: { ctx.ocrDescriber.describe(settleTimeoutUs: 0)?.elements })
    }

    /// The reply of an action that passed (`reply`), followed by the check of `expectation`.
    /// The call fails when the text never showed or the screen never changed.
    static func check(
        _ expectation: ActionExpectation, after reply: String,
        ctx: TargetContext, registry: TargetRegistry, policy: PermissionPolicy
    ) -> MCPToolResult {
        let executor = InlineStepRunner.executor(for: ctx, registry: registry)
        // The check ends with the screen as it is now; the action's own read of it is older.
        let action = reply.range(of: screenNowMarker).map { String(reply[..<$0.lowerBound]) } ?? reply
        guard let step = expectation.textStep else {
            guard case .change(let baseline) = expectation.target else { return .text(reply) }
            let timeout = expectation.timeoutSeconds ?? executor.config.waitForTimeoutSeconds
            let outcome = ScreenChangeWait.run(
                // The reader that took the baseline: another one (icon detection on top
                // of OCR) reads the same screen differently and would pass as a change.
                from: baseline, timeoutSeconds: timeout, describer: executor.ocrDescriber,
                isCancelled: { executor.call.isCancelled })
            let text = action + "\n\nExpected after it: " + outcome.text
            return outcome.changed ? .text(text) : .error(text)
        }
        let report = InlineStepRunner.run([step], executor: executor, policy: policy)
        let text = action + "\n\nExpected after it:\n" + report.text
        return report.failed ? .error(text) : .text(text)
    }
}

extension ActionExpectation {
    /// Where a reply's read of the screen after the action starts.
    static let screenNowMarker = "\n\nScreen now: "
}

/// Why `expect`, `expect_change` or `expect_timeout` was refused.
struct ExpectationRefusal: Error, Equatable {
    let message: String
}
