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
// ABOUTME: Tests for ExplorerUtilities' shared scroll swipes and Home press used by the explorer.
// ABOUTME: Pins the configured swipe positions, the full-height scroll-back, and Home without a menu command.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class ExplorerUtilitiesScrollHomeTests: XCTestCase {

    private let window = CGSize(width: 410, height: 890)

    func testScrollDownSwipesAtTheConfiguredPositions() {
        let input = MockExplorerInput()

        let swipe = ExplorerUtilities.scrollDown(input: input, windowSize: window)

        XCTAssertEqual(input.swipes.count, 1)
        let sent = input.swipes[0]
        XCTAssertEqual(sent.fromX, 205)
        XCTAssertEqual(sent.toX, 205)
        XCTAssertEqual(sent.fromY, 890 * EnvConfig.scrollSwipeFromYFraction, accuracy: 0.001)
        XCTAssertEqual(sent.toY, 890 * EnvConfig.scrollSwipeToYFraction, accuracy: 0.001)
        XCTAssertEqual(swipe.fromY, sent.fromY)
        XCTAssertEqual(swipe.toY, sent.toY)
    }

    func testScrollBackUpSendsFullHeightSwipesDown() {
        let input = MockExplorerInput()

        ExplorerUtilities.scrollBackUp(input: input, windowSize: window, swipes: 3)

        XCTAssertEqual(input.swipes.count, 3)
        for sent in input.swipes {
            XCTAssertEqual(sent.fromY, 890 * ExplorerUtilities.scrollBackFromYFraction, accuracy: 0.001)
            XCTAssertEqual(sent.toY, 890 * ExplorerUtilities.scrollBackToYFraction, accuracy: 0.001)
            XCTAssertLessThan(sent.fromY, sent.toY, "Scroll-back swipes move the finger down")
        }
    }

    func testScrollBackUpWithNoSwipesSendsNothing() {
        let input = MockExplorerInput()

        ExplorerUtilities.scrollBackUp(input: input, windowSize: window, swipes: 0)

        XCTAssertTrue(input.swipes.isEmpty)
    }

    func testPressHomeWithoutBridgeSendsNothingAndReadsNothing() {
        let input = MockExplorerInput()
        let describer = MockExplorerDescriber(screens: [
            ScreenDescriber.DescribeResult(elements: makeExplorerElements(["Feed"]), screenshotBase64: "img"),
        ])

        let outcome = ExplorerUtilities.pressHome(bridge: nil, input: input, describer: describer)

        guard case .failed = outcome else {
            return XCTFail("Expected .failed without a bridge, got \(outcome)")
        }
        XCTAssertTrue(input.keys.isEmpty, "No key may stand in for the Home command")
        XCTAssertTrue(input.taps.isEmpty)
        XCTAssertEqual(describer.callCount, 0, "No frame is read when nothing can be pressed")
    }

    func testPressHomeOnATargetWithoutTheHomeCommandFailsWithoutAKey() {
        let input = MockExplorerInput()
        let describer = MockExplorerDescriber(screens: [
            ScreenDescriber.DescribeResult(elements: makeExplorerElements(["Feed"]), screenshotBase64: "img"),
        ])

        let outcome = ExplorerUtilities.pressHome(
            bridge: StubWindowBridge(), input: input, describer: describer)

        guard case .failed(let reason) = outcome else {
            return XCTFail("Expected .failed on a bridge with no menu command, got \(outcome)")
        }
        XCTAssertTrue(reason.contains("press_home"), "Got: \(reason)")
        XCTAssertTrue(input.keys.isEmpty)
    }

    /// Returning across a dead edge presses Home; with no bridge to press it on,
    /// the explorer taps back instead of sending a keyboard shortcut.
    func testReturningAcrossADeadEdgeWithoutBridgeTapsBack() {
        let session = ExplorationSession()
        session.start(appName: "TestApp", goal: "test")
        session.capture(
            elements: makeExplorerElements(["General", "About"]), hints: [], icons: [],
            actionType: nil, arrivedVia: nil, screenshotBase64: "img0"
        )
        let explorer = BFSExplorer(
            session: session, budget: ExplorationBudget.default, windowSize: window)
        explorer.markStarted()
        let child = makeExplorerElements(["Dead End"], startY: 300)
        _ = session.currentGraph.recordTransition(
            elements: child, icons: [], hints: [], screenshot: "img1",
            actionType: "tap", elementText: "General", displayLabel: nil,
            screenType: .detail, edgeType: .dead
        )
        let describer = MockExplorerDescriber(screens: [
            ScreenDescriber.DescribeResult(elements: child, screenshotBase64: "img1"),
        ])
        let input = MockExplorerInput()

        _ = explorer.stepReturning(depthRemaining: 1, describer: describer, input: input)

        XCTAssertTrue(input.keys.isEmpty, "No Cmd+Shift+H: Home goes through the menu command only")
        XCTAssertEqual(input.taps.count, 1, "The failed Home press falls to one back tap")
    }
}
