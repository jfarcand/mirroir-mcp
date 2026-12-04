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
// ABOUTME: BFSExplorer `.exploring` phase, after the tap — record the transition, then follow it.
// ABOUTME: A new screen joins the frontier and is backed out of; a known one is backed out of; a dead tap is marked.

import Foundation
import HelperLib

extension BFSExplorer {

    // MARK: - Record

    /// Classify the screen and the edge a tap led to, record the transition in
    /// the graph and the session, count the action, and update the edge's Q-value.
    func recordTapTransition<S: ExplorationStrategy>(
        _ ranked: RankedElement, fingerprint: String,
        afterResult: ScreenDescriber.DescribeResult, strategy: S.Type
    ) -> (TransitionResult, EdgeType) {
        let target = ranked.point
        let label = ranked.displayLabel

        let screenType = strategy.classifyScreen(
            elements: afterResult.elements, hints: afterResult.hints
        )

        // Classify edge type for intelligent backtracking, then record transition
        let edgeType = graph.node(for: fingerprint).map { sourceNode in
            EdgeClassifier.classify(
                sourceNode: sourceNode, destinationElements: afterResult.elements,
                destinationHints: afterResult.hints, tappedElement: target,
                screenHeight: windowSize.height)
        } ?? .push
        let transition = graph.recordTransition(
            elements: afterResult.elements, icons: afterResult.icons,
            hints: afterResult.hints, screenshot: afterResult.screenshotBase64,
            actionType: "tap", elementText: target.text, displayLabel: label,
            screenType: screenType, edgeType: edgeType
        )

        // Record in session for flat screen list
        session.capture(
            elements: afterResult.elements, hints: afterResult.hints,
            icons: afterResult.icons, actionType: "tap",
            arrivedVia: target.text, displayLabel: label,
            screenshotBase64: afterResult.screenshotBase64,
            skipGraphTransition: true
        )

        lock.lock()
        actionCount += 1
        lock.unlock()
        frontierManager.incrementActionsOnCurrentScreen()

        let transitionDesc: String
        switch transition {
        case .newScreen: transitionDesc = "new_screen"
        case .revisited: transitionDesc = "revisited"
        case .duplicate: transitionDesc = "no_navigation"
        }
        DebugLog.log("bfs", "tapped \"\(label)\" at (\(Int(target.tapX)),\(Int(target.tapY))) → \(transitionDesc)")
        // Update learned Q-value for this edge (Fastbot2 pattern)
        (graph as? NavigationGraph)?.updateQValue(
            fromFingerprint: fingerprint, displayLabel: label, result: transition)
        reporter.recordAction(
            fingerprint: fingerprint,
            entry: ExplorationReportFormatter.ActionEntry(
                label: label, x: target.tapX, y: target.tapY,
                result: transitionDesc, skippedByCache: false)
        )
        return (transition, edgeType)
    }

    // MARK: - Follow

    /// Act on a recorded transition: queue a new screen and back out of it,
    /// back out of a known screen, or mark a tap that changed nothing as dead.
    func followTransition(
        _ transition: TransitionResult, edgeType: EdgeType, ranked: RankedElement,
        screen: FrontierScreen, afterResult: ScreenDescriber.DescribeResult,
        describer: ScreenDescribing, input: InputProviding
    ) -> ExploreStepResult {
        let currentFP = screen.fingerprint
        let target = ranked.point
        let label = ranked.displayLabel

        switch transition {
        case .newScreen(let fp):
            coverageMonitor.recordDiscovery()
            let childDepth = screen.depth + 1
            if childDepth < budget.maxDepth && graph.nodeCount < budget.maxScreens {
                let newPath = screen.pathFromRoot + [PathSegment(
                    elementText: target.text, tapX: target.tapX, tapY: target.tapY
                )]
                // Deep lineage is inherited: a screen reached through a
                // `## Deep Tabs` tab, or through any descendant of one, keeps
                // frontier priority so the whole subtree explores first.
                let deepTabs = session.currentAppDescription?.deepTabs ?? []
                let viaDeepTab = deepTabs.contains {
                    $0.caseInsensitiveCompare(label) == .orderedSame
                }
                frontierManager.enqueue(FrontierScreen(
                    fingerprint: fp, pathFromRoot: newPath, depth: childDepth,
                    isDeepLineage: screen.isDeepLineage || viaDeepTab
                ))
            }

            // Tap back and verify we returned to the expected screen.
            DebugLog.log("bfs", "backtracking to \(currentFP.prefix(8)) after new screen")
            if let lostResult = tapBackAndVerify(
                expectedFP: currentFP, afterElements: afterResult.elements,
                describer: describer, input: input, edgeType: edgeType
            ) {
                DebugLog.log("bfs", "BACKTRACK FAILED — phase changing, remaining plan items lost")
                return lostResult
            }
            DebugLog.log("bfs", "backtrack OK — continuing on \(currentFP.prefix(8))")

            return .continue(
                description: "Tapped \"\(label)\" → new screen (\(graph.nodeCount) total)"
            )

        case .revisited:
            // Already-known screen — tap back, verify, don't re-explore
            DebugLog.log("bfs", "backtracking to \(currentFP.prefix(8)) after revisit")
            if let lostResult = tapBackAndVerify(
                expectedFP: currentFP, afterElements: afterResult.elements,
                describer: describer, input: input, edgeType: edgeType
            ) {
                DebugLog.log("bfs", "BACKTRACK FAILED on revisit — phase changing")
                return lostResult
            }

            return .continue(description: "Tapped \"\(label)\" → revisited screen")

        case .duplicate:
            // Mark this edge as dead so future exploration plans skip it
            graph.markEdgeDead(fromFingerprint: currentFP, displayLabel: label)
            graph.appendRecoveryEvent(PostActionVerifier.buildEvent(
                category: .deadTap,
                screenFingerprint: currentFP,
                description: "Tapped \"\(label)\" but screen did not change"
            ))
            DebugLog.log("bfs", "dead tap: \"\(label)\" on \(currentFP.prefix(8))")
            return .continue(description: "Tapped \"\(label)\" → dead tap (marked)")
        }
    }
}
