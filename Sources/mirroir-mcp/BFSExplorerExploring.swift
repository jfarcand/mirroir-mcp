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
// ABOUTME: BFSExplorer `.exploring` phase — read, calibrate, plan, pick a target, tap it and observe.
// ABOUTME: Each stage is a named method; recording and following the transition live in BFSExplorerTransition.

import Foundation
import HelperLib

/// What a stage of the `.exploring` phase hands to the next: a value to go on
/// with, or the step result that ends this step early.
enum ExploringStage<Value> {
    case proceed(Value)
    case exit(ExploreStepResult)
}

extension BFSExplorer {

    /// Explore one element on the current frontier screen, tap back if it navigated.
    ///
    /// Order matters: the element is marked visited and its tap recorded in the
    /// tap cache before the tap is sent, so a step that ends early after the tap
    /// never retries it.
    func stepExploring<S: ExplorationStrategy>(
        screen: FrontierScreen,
        describer: ScreenDescribing,
        input: InputProviding,
        strategy: S.Type
    ) -> ExploreStepResult {
        let currentFP = screen.fingerprint
        let appObstacles = session.currentAppDescription?.obstacleMode == .auto
            ? (session.currentAppDescription?.obstacles ?? []) : []

        let result: ScreenDescriber.DescribeResult
        switch readExploringScreen(describer: describer, input: input, obstacles: appObstacles) {
        case .exit(let exit): return exit
        case .proceed(let read): result = read
        }

        let viewportElements: [TapPoint]
        switch calibrateIfNeeded(fingerprint: currentFP, result: result, describer: describer, input: input) {
        case .exit(let exit): return exit
        case .proceed(let elements): viewportElements = elements
        }
        // Log all OCR elements so we can compare with what's visible on screen
        let ocrTexts = viewportElements.map { "\($0.text)@(\(Int($0.tapX)),\(Int($0.tapY)))" }
        DebugLog.log("bfs", "OCR elements (\(viewportElements.count)): \(ocrTexts.joined(separator: ", "))")

        buildPlanIfMissing(fingerprint: currentFP, viewportElements: viewportElements, icons: result.icons)

        let ranked: RankedElement
        switch nextTarget(
            screen: screen, result: result, viewportElements: viewportElements,
            describer: describer, input: input, strategy: strategy
        ) {
        case .exit(let exit): return exit
        case .proceed(let next): ranked = next
        }

        if let skipped = skipUntappableTarget(ranked, fingerprint: currentFP) { return skipped }
        claimTarget(ranked, fingerprint: currentFP)

        let afterResult: ScreenDescriber.DescribeResult
        switch tapAndObserve(
            ranked, viewportElementCount: viewportElements.count,
            describer: describer, input: input, obstacles: appObstacles
        ) {
        case .exit(let exit): return exit
        case .proceed(let after): afterResult = after
        }

        let (transition, edgeType) = recordTapTransition(
            ranked, fingerprint: currentFP, afterResult: afterResult, strategy: strategy)
        return followTransition(
            transition, edgeType: edgeType, ranked: ranked, screen: screen,
            afterResult: afterResult, describer: describer, input: input)
    }

    // MARK: - Read

    /// OCR the current screen, dismissing any system alert or app-specific
    /// obstacle, and end the step when the app was left or the screen is a trap.
    func readExploringScreen(
        describer: ScreenDescribing, input: InputProviding, obstacles: [ObstacleRule]
    ) -> ExploringStage<ScreenDescriber.DescribeResult> {
        guard let result = ExplorerUtilities.dismissAlertIfPresent(
            describer: describer, input: input, obstacles: obstacles
        ) else {
            return .exit(.paused(reason: "Failed to capture screen during exploration"))
        }

        if let exit = handleContextEscape(elements: result.elements, input: input, describer: describer) {
            return .exit(exit)
        }

        // Self-re-arming trap: an obstacle trigger that dismissAlertIfPresent could
        // not clear (e.g. the Story camera). It cannot be escaped in-app, so reset
        // our position to root and signal the loop to force-quit + cold-relaunch.
        if let trigger = ExplorerUtilities.persistentObstacle(
            elements: result.elements, obstacles: obstacles) {
            DebugLog.log("bfs", "TRAP at step start: stuck on '\(trigger)' — requesting force-quit recovery")
            graph.setCurrentFingerprint(graph.rootFingerprint)
            frontierManager.phase = .atRoot
            return .exit(.trapped(reason: "screen stuck on '\(trigger)' (cannot be dismissed in-app)"))
        }
        return .proceed(result)
    }

    // MARK: - Calibrate

    /// Calibrate this screen if not already done: scroll full page to discover all
    /// elements, then optionally run component detection + validation.
    /// - Returns: The viewport elements to plan from.
    func calibrateIfNeeded(
        fingerprint: String, result: ScreenDescriber.DescribeResult,
        describer: ScreenDescribing, input: InputProviding
    ) -> ExploringStage<[TapPoint]> {
        var viewportElements = result.elements
        guard !calibratedScreens.contains(fingerprint) else { return .proceed(viewportElements) }

        let calResult = calibrateScreen(
            fingerprint: fingerprint, describer: describer, input: input,
            skipComponentDetection: skipCalibration,
            icons: result.icons
        )
        calibratedScreens.insert(fingerprint)
        switch calResult {
        case .failed(let reason):
            lock.lock(); isFinished = true; lock.unlock()
            return .exit(.paused(reason: reason))
        case .ok(let viewportMayHaveShifted):
            // Re-OCR only when calibration scrolled and found novel content.
            // The scroll-back may not land at exactly the original position,
            // so fresh elements prevent the resolver from scrolling unnecessarily.
            if viewportMayHaveShifted, let fresh = describer.describe() {
                viewportElements = fresh.elements
            }
        }
        return .proceed(viewportElements)
    }

    // MARK: - Plan

    /// Build plan from CURRENT viewport if none exists (per-viewport approach).
    func buildPlanIfMissing(
        fingerprint: String, viewportElements: [TapPoint], icons: [IconDetector.DetectedIcon]
    ) {
        guard graph.screenPlan(for: fingerprint) == nil else { return }
        let canonicalElements = ExplorationRNG.canonicalOrder(viewportElements)
        let classified = ElementClassifier.classify(
            canonicalElements, budget: budget, screenHeight: windowSize.height
        )
        let visitedElements = graph.node(for: fingerprint)?.visitedElements ?? []
        let plan = buildScreenPlan(
            classified: classified, visitedElements: visitedElements,
            icons: icons
        )
        graph.setScreenPlan(for: fingerprint, plan: applyQBoostIfAvailable(plan: plan, fingerprint: fingerprint))
        DebugLog.log("bfs", "=== VIEWPORT \(frontierManager.currentViewportIndex + 1)/\(frontierManager.totalViewpoints) ===")
        DebugLog.log("bfs", "viewport elements: \(viewportElements.count)")
        DebugLog.log("bfs", "components matched: \(plan.count)")
        let planTexts = plan.map { "\($0.displayLabel)(y=\(Int($0.point.tapY)), score=\(String(format: "%.1f", $0.score)))" }
        DebugLog.log("bfs", "click plan: \(planTexts)")
    }

    // MARK: - Next Target

    /// The next plan item to tap, resolved against fresh viewport coordinates.
    /// When the viewport has none left (or the per-screen action budget is
    /// spent), scrolls to the next viewport, asks the plateau advisor, or
    /// finishes the screen — each of which ends the step.
    func nextTarget<S: ExplorationStrategy>(
        screen: FrontierScreen, result: ScreenDescriber.DescribeResult, viewportElements: [TapPoint],
        describer: ScreenDescribing, input: InputProviding, strategy: S.Type
    ) -> ExploringStage<RankedElement> {
        let currentFP = screen.fingerprint
        // Resolve next plan item against fresh viewport coordinates
        let rankedElement = resolveNextPlanItem(
            currentFP: currentFP, viewportElements: viewportElements,
            describer: describer, input: input, strategy: strategy
        )

        let currentActions = frontierManager.actionsOnCurrentScreen

        let visited = graph.node(for: currentFP)?.visitedElements ?? []
        DebugLog.log("bfs", "exploring depth=\(screen.depth) fp=\(currentFP.prefix(8)) " +
            "actions=\(currentActions)/\(budget.maxActionsPerScreen) " +
            "visited=\(visited) next=\(rankedElement?.displayLabel ?? "nil")")

        if let ranked = rankedElement, currentActions < budget.maxActionsPerScreen {
            return .proceed(ranked)
        }

        // Current viewport exhausted — scroll down to next viewport and rebuild plan.
        // Clear the plan so the next step builds a fresh one from the new viewport.
        if let scrollResult = performScrollIfAvailable(
            currentFP: currentFP, input: input, describer: describer
        ) {
            graph.clearScreenPlan(for: currentFP)
            frontierManager.advanceViewport()
            frontierManager.resetActionsOnCurrentScreen()
            DebugLog.log("bfs", "=== VIEWPORT \(frontierManager.currentViewportIndex)/\(frontierManager.totalViewpoints) — scrolled down, plan cleared ===")
            return .exit(scrollResult)
        }

        // Plan exhausted on this screen. If systematic coverage has
        // plateaued (discovery rate fell off but the run hasn't timed out
        // into exhaustion yet), ask the AI advisor for one more element to
        // try before declaring the screen done. No-op unless an advisor is
        // configured AND CoverageMonitor is in the `.plateau` phase.
        if let advisorStep = tryPlateauAdvisor(
            fingerprint: currentFP,
            screenshotBase64: result.screenshotBase64,
            viewportElements: viewportElements,
            input: input
        ) {
            return .exit(advisorStep)
        }

        // Done with this screen — no more viewports to scroll to
        let visitedCount = graph.node(for: currentFP)?.visitedElements.count ?? 0
        DebugLog.log("bfs", "=== SCREEN DONE depth=\(screen.depth) visited=\(visitedCount) items ===")
        if screen.depth == 0 {
            frontierManager.phase = .atRoot
        } else {
            frontierManager.phase = .returning(depthRemaining: screen.depth)
        }
        return .exit(.continue(description: "Finished exploring depth-\(screen.depth) screen"))
    }

    /// Skip a target that must not be tapped: outside the safe zone, or near a
    /// point already tapped on this screen. A skipped target is marked visited.
    /// - Returns: The step result for the skip, or nil to tap the target.
    func skipUntappableTarget(_ ranked: RankedElement, fingerprint: String) -> ExploreStepResult? {
        let target = ranked.point
        let label = ranked.displayLabel

        // Global safe zone stencil: reject taps outside the app content area.
        // Fractions come from the target profile (orientation-aware for iPhone,
        // orientation-invariant for macOS). Breadth-navigation items (tab bar)
        // are exempt from the bottom margin because they sit at the very bottom.
        let zones = currentLayoutZones
        let safeMinY = windowSize.height * zones.safeZone.minTapYFraction
        let safeMaxY = windowSize.height * zones.safeZone.maxTapYFraction
        let outsideBottom = !ranked.isBreadthNavigation && target.tapY > safeMaxY
        if target.tapY < safeMinY || outsideBottom
            || target.tapX < 0 || target.tapX > windowSize.width {
            DebugLog.log("bfs", "STENCIL \"\(label)\" at (\(Int(target.tapX)),\(Int(target.tapY))) — " +
                "outside safe zone (y: \(Int(safeMinY))–\(Int(safeMaxY))" +
                "\(ranked.isBreadthNavigation ? ", breadth-exempt" : ""))")
            graph.markElementVisited(fingerprint: fingerprint, elementText: label)
            return .continue(description: "Skipped \"\(label)\" — outside safe zone")
        }

        // Check tap area cache — skip if we already tapped near these coordinates
        if graph.wasAlreadyTapped(fingerprint: fingerprint, x: target.tapX, y: target.tapY) {
            DebugLog.log("bfs", "SKIP \"\(label)\" at (\(Int(target.tapX)),\(Int(target.tapY))) — " +
                "already tapped nearby (cache has \(graph.tapCount(for: fingerprint)) entries)")
            graph.markElementVisited(fingerprint: fingerprint, elementText: label)
            reporter.recordCacheHit(fingerprint: fingerprint)
            reporter.recordAction(
                fingerprint: fingerprint,
                entry: ExplorationReportFormatter.ActionEntry(
                    label: label, x: target.tapX, y: target.tapY,
                    result: "cache_skip", skippedByCache: true)
            )
            return .continue(description: "Skipped \"\(label)\" — already tapped nearby")
        }
        return nil
    }

    /// Mark the target visited, retire a breadth label globally, and record the
    /// tap in the tap cache — all before the tap is sent.
    func claimTarget(_ ranked: RankedElement, fingerprint: String) {
        let target = ranked.point
        let label = ranked.displayLabel

        // Mark visited using displayLabel (unique per component) to avoid
        // collisions when multiple components share the same raw text (e.g. "icon").
        graph.markElementVisited(fingerprint: fingerprint, elementText: label)

        // Mark breadth_navigation components (e.g. tab bar items) as globally visited
        // so they are not re-tapped from every child screen. Gated on the plan
        // item's breadth role, not just the label string: an organic content
        // element whose OCR text happens to equal a registered tab name must not
        // globally retire the real tab before it has been explored.
        if ranked.isBreadthNavigation && graph.isBreadthLabel(label) {
            graph.markGloballyVisited(label: label)
            DebugLog.log("bfs", "globally visited breadth label: \"\(label)\"")
        }

        // Record tap coordinates in cache before tapping
        graph.recordTap(fingerprint: fingerprint, x: target.tapX, y: target.tapY)
    }

    // MARK: - Tap and Observe

    /// Tap the target and read the screen it led to, ending the step when the
    /// read fails, the app was left, or the tap opened a trap.
    func tapAndObserve(
        _ ranked: RankedElement, viewportElementCount: Int,
        describer: ScreenDescribing, input: InputProviding, obstacles: [ObstacleRule]
    ) -> ExploringStage<ScreenDescriber.DescribeResult> {
        let target = ranked.point
        let label = ranked.displayLabel

        // Tap the element and validate the result with vision
        _ = input.tap(x: target.tapX, y: target.tapY)
        usleep(EnvConfig.stepSettlingDelayMs * 1000)
        // OCR the resulting screen to validate the tap actually did something
        guard let afterResult = ExplorerUtilities.dismissAlertIfPresent(
            describer: describer, input: input, obstacles: obstacles
        ) else {
            return .exit(.paused(reason: "Failed to capture screen after tap"))
        }
        DebugLog.log("bfs", "tap validation: \"\(label)\" — before=\(viewportElementCount) elements, " +
            "after=\(afterResult.elements.count) elements")

        // Re-check context after tap: if we accidentally triggered the home gesture,
        // detect it early. The improved AppContextDetector (nav-bar title + single-word
        // ratio filters) prevents false positives on chart/data screens.
        if let exit = handleContextEscape(elements: afterResult.elements, input: input, describer: describer) {
            return .exit(exit)
        }

        // Trap: the tap opened a self-re-arming screen we can't dismiss (Story
        // camera). The element is already marked visited (above), so reset to root
        // and request a force-quit recovery rather than recording the trap as a screen.
        if let trigger = ExplorerUtilities.persistentObstacle(
            elements: afterResult.elements, obstacles: obstacles) {
            DebugLog.log("bfs", "TRAP: tap \"\(label)\" opened a screen stuck on '\(trigger)' — requesting recovery")
            graph.setCurrentFingerprint(graph.rootFingerprint)
            frontierManager.phase = .atRoot
            return .exit(.trapped(reason: "tapping \"\(label)\" opened a screen stuck on '\(trigger)'"))
        }
        return .proceed(afterResult)
    }
}
