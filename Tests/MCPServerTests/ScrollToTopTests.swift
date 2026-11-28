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
// ABOUTME: Tests scroll_to_top (carnet#115): the top is two still status-bar taps in a row, not one.
// ABOUTME: A list that keeps moving is not confirmed, and a failed capture or tap fails the call.

import CoreGraphics
import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class ScrollToTopTests: XCTestCase {

    /// A list `rowsAbove` scroll steps below its top: each tap that `lands` moves it one step up.
    private func run(rowsAbove: Int, maxTaps: Int = 5, lands: @escaping (Int) -> Bool = { _ in true },
                     capture: Bool = true, animated: Bool = false) -> (ScrollToTop.Outcome, StubInput) {
        let input = StubInput()
        var reads = 0
        let outcome = ScrollToTop.run(
            point: CGPoint(x: 40, y: 12), band: 0.1 ... 0.9, windowHeight: 200, maxTaps: maxTaps, input: input,
            frame: {
                guard capture else { return nil }
                let landed = (0 ..< input.tapCalls.count).filter { lands($0 + 1) }.count
                reads += 1
                return listRead(offset: max(0, rowsAbove - landed) * 45, frameSeed: animated ? reads : 0)
            })
        return (outcome, input)
    }

    func testAListBelowItsTopScrollsUpThenTwoStillTapsConfirmIt() {
        let (outcome, input) = run(rowsAbove: 1)
        XCTAssertEqual(outcome, .atTop(taps: 3, moved: true))
        XCTAssertEqual(input.tapCalls.count, 3)
    }

    func testAListAtItsTopTakesTwoTaps() {
        XCTAssertEqual(run(rowsAbove: 0).0, .atTop(taps: 2, moved: false))
    }

    func testOneLostTapIsNotTakenForTheTop() {
        // Tap 1 is lost, tap 2 scrolls, then two still taps.
        let (outcome, _) = run(rowsAbove: 1, lands: { $0 != 1 })
        XCTAssertEqual(outcome, .atTop(taps: 4, moved: true))
    }

    func testAListStillMovingWhenTheBudgetEndsIsNotConfirmed() {
        let (outcome, input) = run(rowsAbove: 10, maxTaps: 4)
        XCTAssertEqual(outcome, .notConfirmed(taps: 4))
        XCTAssertEqual(input.tapCalls.count, 4)
        XCTAssertTrue(outcome.toolReply.isError)
    }

    func testAnAnimatedScreenIsConfirmedOnItsText() {
        XCTAssertEqual(run(rowsAbove: 1, animated: true).0, .atTop(taps: 3, moved: true))
    }

    func testNoCaptureFailsBeforeAnyTap() {
        let (outcome, input) = run(rowsAbove: 1, capture: false)
        XCTAssertEqual(outcome, .failed("Could not capture the screen"))
        XCTAssertTrue(input.tapCalls.isEmpty)
    }

    func testTheTapLandsOnTheClockOCRReadsInTheStatusBar() {
        let elements = [TapPoint(text: "Aujourd'hui", tapX: 60, tapY: 90, confidence: 0.9),
                        TapPoint(text: "19:55 1", tapX: 52, tapY: 31, confidence: 0.9)]
        XCTAssertEqual(ScrollToTop.clockPoint(in: elements, windowHeight: 700, statusBarZone: 0.1),
                       CGPoint(x: 52, y: 31))
    }

    func testATimeBelowTheStatusBarIsNotTheClock() {
        let elements = [TapPoint(text: "Départ 19:55", tapX: 120, tapY: 300, confidence: 0.9)]
        XCTAssertNil(ScrollToTop.clockPoint(in: elements, windowHeight: 700, statusBarZone: 0.1))
    }

    func testNoClockMeansNoTap() {
        let input = StubInput()
        let describer = StubDescriber()
        describer.describeResult = ScreenDescriber.DescribeResult(
            elements: [TapPoint(text: "Video", tapX: 100, tapY: 300, confidence: 0.9)], screenshotBase64: "")
        let policy = PermissionPolicy(skipPermissions: true, config: nil)
        let server = MCPServer(policy: policy, transport: .stdio)
        let registry = makeTestRegistry(bridge: StubBridge(), input: input, describer: describer,
                                        ocrDescriber: describer)
        MirroirMCP.registerScrollToTopTool(server: server, registry: registry)
        let response = server.handleRequest(JSONRPCRequest(
            jsonrpc: "2.0", id: .number(1), method: "tools/call",
            params: .object(["name": .string("scroll_to_top"), "arguments": .object([:])])))
        guard case .object(let result)? = response?.result, case .bool(true)? = result["isError"] else {
            return XCTFail("expected a refusal")
        }
        XCTAssertTrue(input.tapCalls.isEmpty)
    }
}
