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
// ABOUTME: Tests describe_screen's reply builder directly, without a server or a capture.
// ABOUTME: The read is a hand-made DescribeResult; the reply text is the one agents read.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class DescribeScreenReplyTests: XCTestCase {

    private let read = ScreenDescriber.DescribeResult(
        elements: [TapPoint(text: "Search", tapX: 200, tapY: 840, confidence: 0.99)],
        screenshotBase64: "aW1n")

    private func text(_ result: MCPToolResult) -> String {
        if case .text(let text)? = result.content.first { return text }
        return ""
    }

    func testAPausedTargetIsNamedInANote() {
        let reply = DescribeScreenReply.single(
            read, query: nil, textOnly: false, omitScreenshot: true, pausedTarget: "iphone")
        XCTAssertTrue(text(reply).contains("Note: 'iphone' is paused"), text(reply))
        XCTAssertEqual(reply.content.count, 1, "omit_screenshot leaves the image out")
    }

    func testAConnectedTargetHasNoPauseNoteAndKeepsTheImage() {
        let reply = DescribeScreenReply.single(
            read, query: nil, textOnly: false, omitScreenshot: false, pausedTarget: nil)
        XCTAssertFalse(text(reply).contains("is paused"), text(reply))
        XCTAssertTrue(text(reply).contains("Search"), text(reply))
        XCTAssertTrue(text(reply).contains("_meta: ocr_time_ms="), text(reply))
        XCTAssertEqual(reply.content.count, 2)
    }

    /// GitHub #103: when the in-process read was slow and a fresh process
    /// read the frame at fast, the reply's _meta says which level and why.
    func testAFallbackReadIsNamedInMeta() {
        var fellBack = read
        fellBack.textReading = VisionReadReport.Reading(
            number: 3, level: .fast, fallback: "the accurate read took longer than 15 s")
        let reply = text(DescribeScreenReply.single(
            fellBack, query: nil, textOnly: false, omitScreenshot: true, pausedTarget: nil))
        XCTAssertTrue(reply.contains("recognition_level=fast "), reply)
        XCTAssertTrue(reply.contains("ocr_fallback=\"the accurate read took longer than 15 s\""), reply)

        var normal = read
        normal.textReading = VisionReadReport.Reading(number: 4, level: .accurate, fallback: nil)
        let plain = text(DescribeScreenReply.single(
            normal, query: nil, textOnly: false, omitScreenshot: true, pausedTarget: nil))
        XCTAssertTrue(plain.contains("recognition_level=accurate "), plain)
        XCTAssertFalse(plain.contains("ocr_fallback"), plain)
    }
}
