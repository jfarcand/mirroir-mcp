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
// ABOUTME: Tests that a step acting on the device frees a paused session before reading the screen.
// ABOUTME: Read-only steps leave the pause alone; a resume the window refuses fails the step with its reason.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

/// Records the bridge's state each time the screen is read, so a test can see
/// whether the pause was freed before the step looked for its target.
private final class StateRecordingDescriber: ScreenDescribing, @unchecked Sendable {
    let bridge: StubBridge
    var result: ScreenDescriber.DescribeResult?
    var statesAtRead: [WindowState] = []
    /// After this many reads the session pauses, as when the phone is picked up.
    var pauseAfterReads: Int?

    init(bridge: StubBridge) { self.bridge = bridge }

    func describe(settleTimeoutUs: UInt32?) -> ScreenDescriber.DescribeResult? {
        statesAtRead.append(bridge.getState())
        if statesAtRead.count == pauseAfterReads { bridge.state = .paused }
        return result
    }
}

final class StepExecutorPauseTests: XCTestCase {

    private var bridge: StubBridge!
    private var input: StubInput!
    private var describer: StateRecordingDescriber!
    private var executor: StepExecutor!

    override func setUp() {
        super.setUp()
        bridge = StubBridge()
        input = StubInput()
        input.resumes = bridge
        describer = StateRecordingDescriber(bridge: bridge)
        describer.result = ScreenDescriber.DescribeResult(elements: [
            TapPoint(text: "Météo", tapX: 40, tapY: 120, confidence: 0.9),
        ], screenshotBase64: "img")
        executor = StepExecutor(
            bridge: bridge, input: input, describer: describer, capture: StubCapture(),
            config: StepExecutorConfig(
                waitForTimeoutSeconds: 1, settlingDelayMs: 0,
                screenshotDir: NSTemporaryDirectory() + "pause-\(UUID().uuidString)", dryRun: false))
    }

    /// carnet#127: a text tap on a paused session read the pause overlay, freed
    /// the pause, then refused the tap because its point came from the overlay.
    func testATapOnAPausedSessionFreesItBeforeReadingTheScreen() {
        bridge.state = .paused
        let result = executor.execute(step: .tap(label: "Météo"), stepIndex: 0, skillName: "t")
        XCTAssertEqual(result.status, .passed, result.message ?? "")
        XCTAssertEqual(input.ensureConnectedCalls, ["tap"])
        XCTAssertEqual(describer.statesAtRead, [.connected], "the screen is read once the session is back")
        XCTAssertEqual(input.tapCalls.count, 1)
    }

    func testAResumeTheWindowRefusesFailsTheStepWithItsReason() {
        bridge.state = .paused
        input.ensureConnectedResult = "Target 'iphone' is paused: iPhone in use. No input was sent."
        let result = executor.execute(step: .tap(label: "Météo"), stepIndex: 0, skillName: "t")
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(result.message, input.ensureConnectedResult)
        XCTAssertTrue(describer.statesAtRead.isEmpty, "nothing is read on the pause overlay")
        XCTAssertTrue(input.tapCalls.isEmpty)
    }

    func testAReadOnlyStepLeavesThePauseAlone() {
        bridge.state = .paused
        _ = executor.execute(step: .assertVisible(label: "Météo"), stepIndex: 0, skillName: "t")
        XCTAssertTrue(input.ensureConnectedCalls.isEmpty)
        XCTAssertEqual(bridge.state, .paused)
    }

    func testAConnectedSessionIsNotTouched() {
        _ = executor.execute(step: .tap(label: "Météo"), stepIndex: 0, skillName: "t")
        XCTAssertTrue(input.ensureConnectedCalls.isEmpty)
        XCTAssertEqual(input.tapCalls.count, 1)
    }

    func testWhichStepsFreeAPause() {
        XCTAssertTrue(StepExecutor.freesPause(.tap(label: "OK")))
        XCTAssertTrue(StepExecutor.freesPause(.launch(appName: "Météo")))
        XCTAssertTrue(StepExecutor.freesPause(.swipe(direction: "up")))
        XCTAssertFalse(StepExecutor.freesPause(.waitFor(label: "OK", timeoutSeconds: nil)))
        XCTAssertFalse(StepExecutor.freesPause(.assertVisible(label: "OK")))
        XCTAssertFalse(StepExecutor.freesPause(.screenshot(label: "s")))
        XCTAssertFalse(StepExecutor.freesPause(.tap(label: "@134,400")), "a point is refused, not freed")
        XCTAssertTrue(StepExecutor.freesPause(.scene(
            skill: "s", budget: SceneBudget(maxFrames: 1, maxTokens: 1, maxSeconds: 1))))
        XCTAssertTrue(StepExecutor.freesPause(.repeatUntil(
            check: ScreenCheck(label: "Done", visible: true), maxIterations: 2, body: .swipe(direction: "up"))))
    }

    func testADryRunPressesNothing() {
        bridge.state = .paused
        let dry = StepExecutor(
            bridge: bridge, input: input, describer: describer, capture: StubCapture(),
            config: StepExecutorConfig(waitForTimeoutSeconds: 1, settlingDelayMs: 0,
                                       screenshotDir: NSTemporaryDirectory(), dryRun: true))
        XCTAssertNil(dry.pauseRefusal(before: .tap(label: "Météo")))
        XCTAssertTrue(input.ensureConnectedCalls.isEmpty)
    }

    /// A pause during a repeat is freed before the next check reads the screen.
    func testARepeatFreesAPauseThatComesDuringTheLoop() {
        describer.pauseAfterReads = 1
        let result = executor.execute(
            step: .repeatUntil(check: ScreenCheck(label: "Done", visible: true), maxIterations: 2, body: .swipe(direction: "up")),
            stepIndex: 0, skillName: "t")
        XCTAssertFalse(describer.statesAtRead.contains(.paused), "\(describer.statesAtRead)")
        XCTAssertFalse(input.ensureConnectedCalls.isEmpty)
        XCTAssertEqual(result.status, .failed, "Done never shows: the loop runs out")
    }

    func testACompiledTapFreesThePauseBeforeReadingTheScreen() {
        bridge.state = .paused
        let compiled = CompiledStepExecutor(
            bridge: bridge, input: input, describer: describer, capture: StubCapture(),
            config: StepExecutorConfig(waitForTimeoutSeconds: 1, settlingDelayMs: 0,
                                       screenshotDir: NSTemporaryDirectory(), dryRun: false))
        let hints = StepHints(compiledAction: .tap, tapX: 40, tapY: 120, matchStrategy: nil,
                              observedDelayMs: nil, scrollCount: nil, scrollDirection: nil)
        _ = compiled.execute(step: .tap(label: "Météo"),
                             compiledStep: CompiledStep(index: 0, type: "tap", label: "Météo", hints: hints),
                             stepIndex: 0, skillName: "t")
        XCTAssertEqual(input.ensureConnectedCalls, ["tap"])
        XCTAssertFalse(describer.statesAtRead.contains(.paused), "\(describer.statesAtRead)")
    }
}
