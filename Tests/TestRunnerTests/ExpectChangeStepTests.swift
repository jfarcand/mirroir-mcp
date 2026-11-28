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
// ABOUTME: Tests for the expect_change step: parsing, replay values, execution and the checks its action passes.
// ABOUTME: The screen is a sequence of stubbed reads; the first is the read taken before the action.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class ExpectChangeStepTests: XCTestCase {

    private var input: StubInput!
    private var describer: StubDescriber!
    private var executor: StepExecutor!

    override func setUp() {
        super.setUp()
        input = StubInput()
        describer = StubDescriber()
        let config = StepExecutorConfig(
            waitForTimeoutSeconds: 1, settlingDelayMs: 0,
            screenshotDir: NSTemporaryDirectory() + "expect-change-\(UUID().uuidString)", dryRun: false)
        executor = StepExecutor(bridge: StubBridge(), input: input, describer: describer,
                                capture: StubCapture(), config: config)
    }

    override func tearDown() {
        _ = try? OwnerPause.resume()
        super.tearDown()
    }

    private func screen(_ texts: String...) -> ScreenDescriber.DescribeResult {
        ScreenDescriber.DescribeResult(
            elements: texts.enumerated().map { index, text in
                TapPoint(text: text, tapX: 100, tapY: Double(100 + 50 * index), confidence: 0.95)
            },
            screenshotBase64: "")
    }

    private var inbox: ScreenDescriber.DescribeResult { screen("Inbox", "Drafts", "Sent", "Archive") }
    private var settings: ScreenDescriber.DescribeResult { screen("Account", "Privacy", "Notifications") }

    private func run(_ raw: String) -> StepResult? {
        guard let step = SkillParser.parseStep(raw) else { return nil }
        return executor.execute(step: step, stepIndex: 0, skillName: "expect-change")
    }

    // MARK: - Parsing

    func testTheStepParsesToItsAction() {
        guard case .expectChange(.tap(let label)) = SkillParser.parseStep("expect_change: tap: Next") else {
            return XCTFail("expected an expect_change around a tap")
        }
        XCTAssertEqual(label, "Next")
        guard case .expectChange(.pressKey(let key, let modifiers)) =
                SkillParser.parseStep("expect_change: press_key: l+command") else {
            return XCTFail("expected an expect_change around a key")
        }
        XCTAssertEqual(key, "l")
        XCTAssertEqual(modifiers, ["command"])
    }

    func testAMissingNestedOrAIOnlyActionIsInvalid() {
        let values = ["expect_change:", "expect_change: bogus: x",
                      #"expect_change: condition: visible "A" -> tap: A"#,
                      "expect_change: expect_change: tap: Next", "expect_change: verify: it worked"]
        for raw in values {
            guard case .invalid(let type, _) = SkillParser.parseStep(raw) else {
                return XCTFail("\(raw) must be invalid, got \(String(describing: SkillParser.parseStep(raw)))")
            }
            XCTAssertEqual(type, ControlFlowSteps.expectChangeKey, raw)
        }
    }

    func testTheStepRoundTripsThroughItsReplayValue() {
        let steps: [SkillStep] = [
            .expectChange(action: .tap(label: "Next")),
            .expectChange(action: .tap(label: "Say \"hi\"")),
            .expectChange(action: .pressKey(keyName: "return", modifiers: [])),
            .expectChange(action: .waitFor(label: "Ready", timeoutSeconds: 5)),
            .expectChange(action: .home),
        ]
        for step in steps {
            let rebuilt = SkillParser.parseStep(key: step.typeKey, rawValue: step.replayValue ?? "")
            XCTAssertEqual(String(describing: rebuilt), String(describing: step),
                           "replay value \(step.replayValue ?? "nil")")
        }
    }

    // MARK: - Running

    func testAnActionThatLeadsToAnotherScreenPasses() {
        describer.describeResults = [inbox, settings]
        let result = run("expect_change: tap: @10,20")
        XCTAssertEqual(result?.status, .passed, result?.message ?? "")
        XCTAssertEqual(input.tapCalls.count, 1)
        XCTAssertTrue(result?.message?.contains("the screen changed after") ?? false, result?.message ?? "")
        XCTAssertFalse(result?.message?.contains(ActionExpectation.screenNowMarker) ?? true,
                       "the step names the outcome, not the screen: \(result?.message ?? "")")
    }

    func testAnActionThatLeavesTheSameScreenFails() {
        describer.describeResult = inbox
        let result = run("expect_change: tap: @10,20")
        XCTAssertEqual(result?.status, .failed)
        XCTAssertEqual(input.tapCalls.count, 1)
        XCTAssertTrue(result?.message?.contains("still read the same after 1s") ?? false, result?.message ?? "")
    }

    func testAnUnreadableScreenSendsNothing() {
        describer.describeResult = nil
        let result = run("expect_change: tap: @10,20")
        XCTAssertEqual(result?.status, .failed)
        XCTAssertTrue(result?.message?.contains("was not sent") ?? false, result?.message ?? "")
        XCTAssertTrue(input.tapCalls.isEmpty)
    }

    func testAFailedActionFailsWithoutWaiting() {
        describer.describeResult = inbox
        input.tapResult = "tap was dropped"
        let result = run("expect_change: tap: @10,20")
        XCTAssertEqual(result?.status, .failed)
        XCTAssertTrue(result?.message?.contains("tap was dropped") ?? false, result?.message ?? "")
        XCTAssertLessThan(result?.durationSeconds ?? 99, 1, "no wait follows a failed action")
    }

    func testTheActionGuardStopsTheAction() {
        describer.describeResults = [inbox, settings]
        executor.actionGuard = { action in
            StepResult(step: action, status: .failed, message: "blocked by guard", durationSeconds: 0)
        }
        let result = run("expect_change: tap: @10,20")
        XCTAssertEqual(result?.status, .failed)
        XCTAssertTrue(result?.message?.contains("blocked by guard") ?? false, result?.message ?? "")
        XCTAssertTrue(input.tapCalls.isEmpty)
    }

    // MARK: - The checks its action passes

    func testTheStepNeedsThePermissionOfItsAction() {
        XCTAssertEqual(InlineStepRunner.toolName(of: .expectChange(action: .tap(label: "Next"))), "tap")
        XCTAssertEqual(InlineStepRunner.toolName(of: .expectChange(action: .launch(appName: "Notes"))),
                       "launch_app")
    }

    func testABlockedAppInsideTheStepIsRefusedBeforeAnything() {
        let policy = PermissionPolicy(skipPermissions: false,
                                      config: PermissionConfig(allow: ["launch_app"], blockedApps: ["Réglages"]))
        guard case .failure(.denied(_, _, let reason)) =
                InlineStepRunner.prepare(["expect_change: launch: Réglages"], policy: policy) else {
            return XCTFail("a blocked app inside expect_change must refuse the run")
        }
        XCTAssertTrue(reason.contains("blocked"), reason)
        guard case .success = InlineStepRunner.prepare(["expect_change: launch: Notes"], policy: policy) else {
            return XCTFail("an allowed app runs")
        }
    }

    func testThePauseStopsTheStep() throws {
        describer.describeResults = [inbox, settings]
        _ = try OwnerPause.pause(reason: nil)
        let result = run("expect_change: tap: @10,20")
        XCTAssertEqual(result?.status, .failed)
        XCTAssertTrue(result?.message?.contains("owner paused") ?? false, result?.message ?? "")
        XCTAssertTrue(input.tapCalls.isEmpty)
    }
}
