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
// ABOUTME: Tests for action counter reset after scroll in the BFS explorer.
// ABOUTME: Verifies that scrolling resets the per-screen action counter and the scroll budget holds.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class BFSExplorerScrollTests: XCTestCase {

    func makeElements(_ texts: [String], startY: Double = 120) -> [TapPoint] {
        makeExplorerElements(texts, startY: startY)
    }

    func makeScreen(
        _ texts: [String], startY: Double = 120, img: String = "img"
    ) -> ScreenDescriber.DescribeResult {
        ScreenDescriber.DescribeResult(
            elements: makeElements(texts, startY: startY), screenshotBase64: img
        )
    }

    // MARK: - BFS: Action Counter Reset After Scroll

    /// After 5 taps exhaust maxActionsPerScreen, a scroll that finds new elements
    /// should reset the counter so the explorer taps the newly discovered elements.
    func testBFSResetsActionCounterAfterScroll() {
        let session = ExplorationSession()
        session.start(appName: "TestApp", goal: "test")

        // Root has 6 elements but only 5 can be tapped before the action limit.
        // The 6th ("Mood") will only be reachable if scroll resets the counter.
        let rootElements = makeElements(
            ["Activity", "Heart", "Sleep", "Steps", "Nutrition"]
        )
        session.capture(
            elements: rootElements, hints: [], icons: [],
            actionType: nil, arrivedVia: nil, screenshotBase64: "img0"
        )

        let budget = ExplorationBudget(
            maxDepth: 2, maxScreens: 30, maxTimeSeconds: 300,
            maxActionsPerScreen: 5, scrollLimit: 1,
            skipPatterns: ExplorationBudget.default.skipPatterns
        )
        let explorer = BFSExplorer(session: session, budget: budget)
        explorer.markStarted()

        // The 6th element appears after scrolling
        let scrolledElements = makeElements(
            ["Activity", "Heart", "Sleep", "Steps", "Nutrition", "Mood"],
            startY: 120
        )
        let moodScreen = makeScreen(["Mood Details"], img: "imgMood")

        // Build the describe sequence.
        // The mock describer returns screens in order; once exhausted it recycles
        // the last entry. Provide generous padding so the explorer can complete
        // all phases (calibration, 5 taps, scroll, Mood tap, backtrack, finish).
        var screens: [ScreenDescriber.DescribeResult] = []
        let rootScreen = makeScreen(
            ["Activity", "Heart", "Sleep", "Steps", "Nutrition"], img: "img0"
        )
        let scrolledScreen = ScreenDescriber.DescribeResult(
            elements: scrolledElements, screenshotBase64: "img0_scrolled"
        )
        let rootWithMood = ScreenDescriber.DescribeResult(
            elements: scrolledElements, screenshotBase64: "img0_scrolled"
        )

        // Calibration scroll: same elements → 0 novel → breaks after 1 describe
        screens.append(rootScreen)

        // Steps 1-5: each does 2 OCR calls (viewport + after-tap → duplicate)
        for _ in 0..<5 {
            screens.append(rootScreen)
            screens.append(rootScreen)
        }

        // Step 6: viewport describe + scroll + after-scroll describe
        screens.append(rootScreen)
        screens.append(scrolledScreen)

        // Step 7: viewport describe (plan rebuilt) + tap Mood + after-tap
        screens.append(rootWithMood)
        screens.append(moodScreen)

        // Backtrack verify + subsequent steps: pad with rootWithMood
        for _ in 0..<6 {
            screens.append(rootWithMood)
        }

        let describer = MockExplorerDescriber(screens: screens)
        let input = MockExplorerInput()

        var results: [ExploreStepResult] = []
        for _ in 0..<12 {
            let result = explorer.step(
                describer: describer, input: input, strategy: MobileAppStrategy.self
            )
            results.append(result)
            if case .finished = result { break }
        }

        // Verify a scroll happened
        XCTAssertGreaterThanOrEqual(input.swipes.count, 1, "Should have scrolled at least once")

        // Verify "Mood" was tapped after scroll reset the counter.
        // Forward taps are at X=205; back taps are at X≈46.
        let forwardTaps = input.taps.filter { $0.x > 100 }
        XCTAssertGreaterThan(forwardTaps.count, 5,
            "Should tap more than 5 elements (scroll revealed new ones). Got \(forwardTaps.count)")

        // Verify the scroll result was reported
        let scrollResults = results.filter {
            if case .continue(let d) = $0 { return d.contains("Scrolled") }
            return false
        }
        XCTAssertEqual(scrollResults.count, 1, "Should have exactly one scroll step")
    }

    // MARK: - Scroll Budget Still Enforced

    /// Every runtime scroll counts against `scrollLimit`, even when each one
    /// reveals new elements: after two scrolls (scrollLimit=2) no third swipe is sent.
    func testScrollBudgetStillEnforced() {
        let session = ExplorationSession()
        session.start(appName: "TestApp", goal: "test")

        let rootElements = makeElements(["ItemA"])
        session.capture(
            elements: rootElements, hints: [], icons: [],
            actionType: nil, arrivedVia: nil, screenshotBase64: "img0"
        )

        let budget = ExplorationBudget(
            maxDepth: 6, maxScreens: 30, maxTimeSeconds: 300,
            maxActionsPerScreen: 1, scrollLimit: 2,
            skipPatterns: ExplorationBudget.default.skipPatterns
        )
        let explorer = BFSExplorer(session: session, budget: budget)
        explorer.markStarted()
        let rootFP = session.currentGraph.currentFingerprint

        // Each scroll discovers one new element
        let describer = MockExplorerDescriber(screens: [
            makeScreen(["ItemA", "ItemB"], img: "img_s1"),
            makeScreen(["ItemA", "ItemB", "ItemC"], img: "img_s2"),
            makeScreen(["ItemA", "ItemB", "ItemC", "ItemD"], img: "img_s3"),
        ])
        let input = MockExplorerInput()

        let first = explorer.performScrollIfAvailable(
            currentFP: rootFP, input: input, describer: describer)
        let second = explorer.performScrollIfAvailable(
            currentFP: rootFP, input: input, describer: describer)
        let third = explorer.performScrollIfAvailable(
            currentFP: rootFP, input: input, describer: describer)

        XCTAssertNotNil(first, "Scroll #1 reveals ItemB")
        XCTAssertNotNil(second, "Scroll #2 reveals ItemC")
        XCTAssertNil(third, "scrollLimit=2 refuses a third scroll")
        XCTAssertEqual(input.swipes.count, 2,
            "Should have scrolled exactly twice (scrollLimit=2)")
    }
}
