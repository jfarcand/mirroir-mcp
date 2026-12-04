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
// ABOUTME: Scrolls through a full page collecting OCR elements for calibration.
// ABOUTME: Deduplicates elements by text to produce a complete element list.

import Foundation
import HelperLib

/// Collects OCR elements across multiple viewports by scrolling.
/// Pure transformation for deduplication; stateful scroll loop for collection.
enum CalibrationScroller {

    /// A snapshot of one scroll position with its visible elements.
    struct Viewpoint: Sendable {
        /// Zero-based index of this viewpoint (0 = initial viewport, no scrolling).
        let index: Int
        /// Elements visible in this viewport, with viewport-relative coordinates.
        let elements: [TapPoint]
    }

    /// Why a full-page collection stopped scrolling.
    enum StopReason: String, Equatable, Sendable {
        /// A scroll revealed (almost) nothing new: the content ended.
        case endOfContent = "end_of_content"
        /// The scroll budget ran out while content was still arriving.
        case maxScrolls = "max_scrolls"
        /// A scroll gesture could not be sent.
        case scrollFailed = "scroll_failed"
        /// The screen could not be read after a scroll.
        case readFailed = "read_failed"
        /// The window size is unknown, so nothing was scrolled.
        case noWindow = "no_window"
    }

    /// Result of a full-page scroll collection.
    struct ScrollResult {
        /// All unique elements found across all viewports.
        let elements: [TapPoint]
        /// Ordered viewpoints: each scroll position with its visible elements.
        /// Viewpoint 0 is the initial viewport (top of page).
        let viewpoints: [Viewpoint]
        /// Number of scroll operations performed.
        let scrollCount: Int
        /// Base64-encoded screenshot of the final viewport.
        let screenshotBase64: String
        /// Total cumulative scroll offset in points (sum of all viewport offsets).
        let totalScrollOffset: Double
        /// Whether scrolling exhausted all content (novelty dropped below threshold).
        let scrollExhausted: Bool
        /// Whether the screen appears to have infinite scroll (every scroll revealed
        /// substantial new content and we hit the max scroll limit).
        let isInfiniteScroll: Bool
        /// Why the scrolling stopped.
        let stopReason: StopReason
        /// The scrolls (1-based) whose distance no shared text measured: the
        /// page was joined to the one before it on an estimate, so rows there
        /// may be missing or repeated.
        var unmeasuredJoins: [Int] = []
    }

    /// Minimum novelty ratio (new elements / total current elements) to continue scrolling.
    /// Below this threshold, the page is considered fully revealed.
    static let exhaustionThreshold: Double = 0.10

    /// Scroll through a full page collecting OCR elements from each viewport.
    ///
    /// Swipes up, OCRs each viewport, deduplicates elements by text content,
    /// and detects scroll exhaustion when content stops changing.
    ///
    /// - Parameters:
    ///   - describer: Screen describer for OCR.
    ///   - input: Input provider for swipe gestures.
    ///   - bridge: Window bridge for getting window dimensions.
    ///   - maxScrolls: Maximum number of scroll attempts.
    ///   - anchor: The point to scroll at, for a list inside the screen; nil
    ///     scrolls the page at the window's configured swipe positions.
    /// - Returns: Aggregated scroll result, or nil if initial OCR fails.
    static func collectFullPage(
        describer: any ScreenDescribing,
        input: any InputProviding,
        bridge: any WindowBridging,
        maxScrolls: Int = EnvConfig.defaultScrollMaxAttempts,
        anchor: CGPoint? = nil
    ) -> ScrollResult? {
        // Start with the current viewport
        guard let firstResult = describer.describe() else {
            return nil
        }

        var lastScreenshot = firstResult.screenshotBase64
        var scrollCount = 0
        var previousElements = firstResult.elements
        var previousTexts = Set(firstResult.elements.map(\.text))
        var cumulativeOffset: Double = 0.0

        guard let windowInfo = bridge.getWindowInfo() else {
            return ScrollResult(
                elements: firstResult.elements,
                viewpoints: [Viewpoint(index: 0, elements: firstResult.elements)],
                scrollCount: 0,
                screenshotBase64: lastScreenshot,
                totalScrollOffset: 0.0,
                scrollExhausted: true,
                isInfiniteScroll: false,
                stopReason: .noWindow
            )
        }

        let windowHeight = Double(windowInfo.size.height)
        let centerX = Double(windowInfo.size.width) / 2.0
        // At an anchor, the same swipe scroll_to sends there; otherwise the page swipe.
        let anchored = anchor.flatMap {
            ScrollSeeker.endpoints(fingerDirection: "up", window: windowInfo.size, around: $0)
        }
        let swipeX = anchored?.fromX ?? centerX
        let scrollFromY = anchored?.fromY ?? windowHeight * EnvConfig.scrollSwipeFromYFraction
        let scrollToY = anchored?.toY ?? windowHeight * EnvConfig.scrollSwipeToYFraction
        var stopReason = StopReason.maxScrolls
        let dedupStrategy = ScrollDedupStrategy(rawValue: EnvConfig.scrollDedupStrategy) ?? .exact

        // Start with first viewport elements (page-absolute Y = viewport Y for first frame)
        var allElements = firstResult.elements
        var viewpoints = [Viewpoint(index: 0, elements: firstResult.elements)]

        // Track scroll exhaustion: true when novelty drops below threshold
        var exhaustionReached = false
        // Track consecutive high-novelty scrolls for infinite scroll detection
        var highNoveltyScrolls = 0

        // Cache the last successfully measured offset so subsequent viewports that
        // fail both anchor and content matching can reuse it instead of the raw
        // swipe estimate. iOS scroll physics are consistent for identical gestures,
        // so a previously measured offset is a much better approximation than the
        // swipe pixel distance (which doesn't account for scroll wheel → iOS mapping).
        var lastMeasuredOffset: Double?
        var unmeasuredJoins: [Int] = []

        for _ in 0..<maxScrolls {
            // Swipe up (scroll content down) using configurable Y positions.
            // The midpoint must land in the upper content area of the window
            // for iPhone Mirroring to accept scroll wheel events.
            let fromX = swipeX
            let fromY = scrollFromY
            let toX = swipeX
            let toY = scrollToY

            if input.swipe(fromX: fromX, fromY: fromY,
                           toX: toX, toY: toY,
                           durationMs: EnvConfig.defaultSwipeDurationMs) != nil {
                stopReason = .scrollFailed
                break
            }

            usleep(EnvConfig.stepSettlingDelayMs * 1000)
            scrollCount += 1

            guard let result = describer.describe() else {
                stopReason = .readFailed
                break
            }

            lastScreenshot = result.screenshotBase64

            // Check scroll exhaustion via novelty ratio.
            // If new elements are less than 10% of current viewport, the page is fully revealed.
            let currentTexts = Set(result.elements.map(\.text))
            let newTexts = currentTexts.subtracting(previousTexts)
            if newTexts.isEmpty {
                exhaustionReached = true
                stopReason = .endOfContent
                break
            }
            let noveltyRatio = currentTexts.isEmpty ? 0.0
                : Double(newTexts.count) / Double(currentTexts.count)
            if noveltyRatio < exhaustionThreshold {
                exhaustionReached = true
                stopReason = .endOfContent
                DebugLog.persist("ScrollExhaustion", "novelty=\(Int(noveltyRatio * 100))% " +
                    "(\(newTexts.count)/\(currentTexts.count)) — exhausted")
                break
            }
            // Track high-novelty scrolls for infinite scroll detection
            if noveltyRatio >= 0.5 {
                highNoveltyScrolls += 1
            }

            // Compute scroll offset using content element matching.
            //
            // Anchor-based offset (fixed nav/tab bar elements) is NOT used here because
            // it measures header collapse distance, not content scroll distance. On apps
            // with collapsing headers (e.g. Santé), anchor offset can be 31pt when the
            // actual content scroll is 337pt — a 10x underestimate that breaks dedup.
            //
            // Cascade: content match → cached content offset → swipe distance estimate.
            let viewportOffset: Double
            let contentResult = ScrollAnchorDetector.computeContentOffset(
                previous: previousElements, current: result.elements,
                windowHeight: windowHeight
            )
            let swipeEstimate = scrollFromY - scrollToY
            let minOffset = EnvConfig.scrollMinOffsetThreshold

            if let content = contentResult, content.scrollOffset > minOffset {
                viewportOffset = content.scrollOffset
                lastMeasuredOffset = content.scrollOffset
                DebugLog.persist("ScrollOffset", "viewport \(scrollCount): content=\(Int(content.scrollOffset)) matches=\(content.anchorCount)")
            } else if let cached = lastMeasuredOffset {
                viewportOffset = cached
                unmeasuredJoins.append(scrollCount)
                DebugLog.persist("ScrollOffset", "viewport \(scrollCount): cached=\(Int(cached)) content=\(contentResult.map { Int($0.scrollOffset) } ?? -1)")
            } else {
                viewportOffset = swipeEstimate
                unmeasuredJoins.append(scrollCount)
                DebugLog.persist("ScrollOffset", "viewport \(scrollCount): fallback=\(Int(swipeEstimate)) content=\(contentResult.map { Int($0.scrollOffset) } ?? -1)")
            }

            cumulativeOffset += viewportOffset

            // Filter stationary elements (status bar, tab bar) from non-first viewports.
            // Viewport 0 already captured all zones; subsequent viewports only contribute
            // content-zone elements. Stationary elements get wrong pageY (shifted by
            // cumulativeOffset) and would survive dedup, creating duplicates.
            let contentTop = windowHeight * ComponentDetector.navBarZoneFraction
            let contentBottom = windowHeight * (1 - ComponentDetector.tabBarZoneFraction)
            let contentElements = result.elements.filter { el in
                el.tapY > contentTop && el.tapY < contentBottom
            }

            viewpoints.append(Viewpoint(index: scrollCount, elements: result.elements))
            allElements = OverlapDeduplicator.merge(
                accumulated: allElements, newViewport: contentElements,
                cumulativeOffset: cumulativeOffset,
                viewportOffset: viewportOffset,
                windowHeight: windowHeight,
                strategy: dedupStrategy
            )

            previousElements = result.elements
            previousTexts.formUnion(currentTexts)
        }

        // Two-pass dedup:
        // 1. Strategy-based dedup (proximity/levenshtein) catches near-misses
        // 2. Exact-text dedup catches duplicates that survived due to pageY inaccuracy
        //    (e.g. same text at different estimated page positions from fallback offsets)
        let beforeCount = allElements.count
        let strategyDeduped = ScrollDeduplicator.deduplicate(allElements, strategy: dedupStrategy)
        let deduped = ScrollDeduplicator.deduplicateExact(strategyDeduped)
        DebugLog.persist("ScrollDedup", "strategy=\(dedupStrategy.rawValue) before=\(beforeCount) after_strategy=\(strategyDeduped.count) after_exact=\(deduped.count) totalOffset=\(Int(cumulativeOffset))")

        // Infinite scroll: hit max scrolls AND most scrolls had high novelty (> 50% each time)
        let hitMaxScrolls = scrollCount >= maxScrolls
        let infiniteScroll = hitMaxScrolls && highNoveltyScrolls > maxScrolls / 2

        return ScrollResult(
            elements: deduped,
            viewpoints: viewpoints,
            scrollCount: scrollCount,
            screenshotBase64: lastScreenshot,
            totalScrollOffset: cumulativeOffset,
            scrollExhausted: exhaustionReached,
            isInfiniteScroll: infiniteScroll,
            stopReason: stopReason,
            unmeasuredJoins: unmeasuredJoins
        )
    }

    /// Deduplicate elements by text content, keeping the element with the latest coordinates.
    /// Useful for merging elements from multiple viewports where the same text appears
    /// at different Y positions due to scrolling.
    static func deduplicateByText(_ elements: [TapPoint]) -> [TapPoint] {
        var seen: [String: TapPoint] = [:]
        for element in elements {
            seen[element.text] = element
        }
        return Array(seen.values).sorted { $0.tapY < $1.tapY }
    }
}
