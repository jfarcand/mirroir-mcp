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
// ABOUTME: Tests the `mirroir-mcp test` preflight: text recognition warms up before a paused session is freed.
// ABOUTME: A cold first read would otherwise fall between Resume and the first step's screen read.

import CoreGraphics
import HelperLib
import XCTest
@testable import mirroir_mcp

/// Reads back the self-test probe and notes how many connection checks the
/// input had seen at that moment, so a test can tell the order of the two.
private final class OrderRecordingRecognizer: TextRecognizing, @unchecked Sendable {
    let input: StubInput
    var failure: (any Error)?
    private(set) var connectChecksSeenAtRead: [Int] = []

    init(input: StubInput) { self.input = input }

    func recognizeText(
        in image: CGImage, windowSize: CGSize, contentBounds: CGRect
    ) throws -> [RawTextElement] {
        connectChecksSeenAtRead.append(input.ensureConnectedCalls.count)
        if let failure { throw failure }
        return [RawTextElement(
            text: TextRecognitionSelfTest.probeText, tapX: 10, textTopY: 10,
            textBottomY: 30, bboxWidth: 100, confidence: 0.99)]
    }
}

private struct ModelCompileFailed: Error {}

final class TestRunnerPreflightTests: XCTestCase {

    private func pausedInput() -> (StubInput, StubBridge) {
        let bridge = StubBridge()
        bridge.state = .paused
        let input = StubInput()
        input.resumes = bridge
        return (input, bridge)
    }

    func testTextRecognitionWarmsUpBeforeThePauseIsFreed() {
        let (input, bridge) = pausedInput()
        let recognizer = OrderRecordingRecognizer(input: input)
        var lines: [String] = []

        let refusal = TestRunner.preflight(input: input, recognizer: recognizer) { lines.append($0) }

        XCTAssertNil(refusal)
        XCTAssertEqual(recognizer.connectChecksSeenAtRead, [0],
                       "the probe must be read before the session is freed")
        XCTAssertEqual(input.ensureConnectedCalls, ["test"])
        XCTAssertEqual(bridge.getState(), .connected)
        XCTAssertTrue(lines.contains { $0.hasPrefix("OCR warm-up read the probe in") }, "\(lines)")
    }

    func testAFailedWarmUpIsReportedAndThePauseIsStillFreed() {
        let (input, bridge) = pausedInput()
        let recognizer = OrderRecordingRecognizer(input: input)
        recognizer.failure = ModelCompileFailed()
        var lines: [String] = []

        let refusal = TestRunner.preflight(input: input, recognizer: recognizer) { lines.append($0) }

        XCTAssertNil(refusal)
        XCTAssertEqual(input.ensureConnectedCalls, ["test"])
        XCTAssertEqual(bridge.getState(), .connected)
        XCTAssertTrue(lines.contains { $0.hasPrefix("OCR warm-up failed:") }, "\(lines)")
    }

    func testARefusedConnectionIsReturned() {
        let (input, _) = pausedInput()
        input.ensureConnectedResult = "iPhone in use"
        let recognizer = OrderRecordingRecognizer(input: input)

        let refusal = TestRunner.preflight(input: input, recognizer: recognizer) { _ in }

        XCTAssertEqual(refusal, "iPhone in use")
        XCTAssertEqual(recognizer.connectChecksSeenAtRead, [0])
    }
}
