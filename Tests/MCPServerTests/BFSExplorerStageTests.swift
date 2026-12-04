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
// ABOUTME: Tests for the named stages of BFSExplorer's `.exploring` phase, one stage at a time.
// ABOUTME: Covers target vetting (safe zone, tap cache), claiming before the tap, and a dead tap's marking.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class BFSExplorerStageTests: XCTestCase {

    private let window = CGSize(width: 410, height: 890)

    private func makeExplorer() -> (BFSExplorer, ExplorationSession) {
        let session = ExplorationSession()
        session.start(appName: "TestApp", goal: "test")
        session.capture(
            elements: makeExplorerElements(["General", "About"]), hints: [], icons: [],
            actionType: nil, arrivedVia: nil, screenshotBase64: "img0"
        )
        let explorer = BFSExplorer(session: session, budget: ExplorationBudget.default, windowSize: window)
        explorer.markStarted()
        return (explorer, session)
    }

    private func ranked(_ text: String, x: Double = 205, y: Double) -> RankedElement {
        RankedElement(point: TapPoint(text: text, tapX: x, tapY: y, confidence: 0.95), score: 1, reason: "")
    }

    func testTargetAboveTheSafeZoneIsSkippedAndMarkedVisited() {
        let (explorer, session) = makeExplorer()
        let fp = session.currentGraph.currentFingerprint

        let skipped = explorer.skipUntappableTarget(ranked("9:41", y: 10), fingerprint: fp)

        guard case .continue(let description) = skipped else {
            return XCTFail("Expected a skip, got \(String(describing: skipped))")
        }
        XCTAssertTrue(description.contains("outside safe zone"))
        XCTAssertTrue(session.currentGraph.node(for: fp)?.visitedElements.contains("9:41") ?? false)
    }

    func testClaimRecordsTheTapSoTheSamePointIsSkippedNextTime() {
        let (explorer, session) = makeExplorer()
        let fp = session.currentGraph.currentFingerprint
        let general = ranked("General", y: 300)

        XCTAssertNil(explorer.skipUntappableTarget(general, fingerprint: fp), "A fresh target is tappable")
        explorer.claimTarget(general, fingerprint: fp)

        XCTAssertTrue(session.currentGraph.node(for: fp)?.visitedElements.contains("General") ?? false)
        let again = explorer.skipUntappableTarget(ranked("General copy", y: 300), fingerprint: fp)
        guard case .continue(let description) = again else {
            return XCTFail("Expected a cache skip, got \(String(describing: again))")
        }
        XCTAssertTrue(description.contains("already tapped nearby"))
    }

    func testATapThatChangesNothingIsMarkedDead() {
        let (explorer, session) = makeExplorer()
        let graph = session.currentGraph
        let fp = graph.currentFingerprint
        let screen = FrontierScreen(fingerprint: fp, pathFromRoot: [], depth: 0)
        let same = ScreenDescriber.DescribeResult(
            elements: makeExplorerElements(["General", "About"]), screenshotBase64: "img0")
        let general = ranked("General", y: 120)

        let (transition, edgeType) = explorer.recordTapTransition(
            general, fingerprint: fp, afterResult: same, strategy: MobileAppStrategy.self)
        let result = explorer.followTransition(
            transition, edgeType: edgeType, ranked: general, screen: screen,
            afterResult: same, describer: MockExplorerDescriber(screens: [same]),
            input: MockExplorerInput())

        guard case .continue(let description) = result else {
            return XCTFail("Expected .continue, got \(result)")
        }
        XCTAssertTrue(description.contains("dead tap"))
        XCTAssertEqual(explorer.stats.actionCount, 1)
    }
}
