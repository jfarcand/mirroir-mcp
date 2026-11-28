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
// ABOUTME: scroll_to_top: taps the iOS status bar until two taps in a row leave the list where it is.
// ABOUTME: One still tap is no proof (a tap can be lost), so the top is declared on two; a budget caps the taps.

import CoreGraphics
import Foundation
import HelperLib

/// Brings the frontmost iOS list back to its top with the system's own
/// gesture, a tap on the status bar, and checks that it got there.
///
/// A status-bar tap on a list already at its top changes nothing, so two still
/// taps in a row mean the top. A swipe down is no check: at the top it pulls
/// the list past its edge and the stretched header reads as movement.
enum ScrollToTop {

    enum Outcome: Equatable {
        /// Two taps in a row changed nothing. `moved` says whether any tap scrolled first.
        case atTop(taps: Int, moved: Bool)
        /// The screen still changed on the last tap the budget allowed.
        case notConfirmed(taps: Int)
        /// A tap failed, or the screen could not be captured.
        case failed(String)
    }

    /// Taps in a row that must leave the screen unchanged.
    static let stillTapsForTop = 2

    /// Where the status bar is tapped: on the clock OCR reads there ("19:55"),
    /// so the tap lands on the phone's own status bar. A point worked out from
    /// the window's size can fall on its edge, outside the phone's picture,
    /// where the click reaches the Mac instead. Nil when no clock shows in the
    /// status bar zone (landscape, a full-screen video): nothing is tapped then.
    static func clockPoint(in elements: [TapPoint], windowHeight: Double, statusBarZone: Double) -> CGPoint? {
        let zoneBottom = windowHeight * statusBarZone
        let clock = elements.first { element in
            element.tapY > 0 && element.tapY <= zoneBottom
                && element.text.range(of: #"\b\d{1,2}[:h.]\d{2}\b"#, options: .regularExpression) != nil
        }
        return clock.map { CGPoint(x: $0.tapX, y: $0.tapY) }
    }

    static func run(point: CGPoint, band: ClosedRange<Double>, windowHeight: Double,
                    maxTaps: Int, input: any InputProviding,
                    frame: () -> ScreenDescriber.DescribeResult?) -> Outcome {
        guard var before = frame() else { return .failed("Could not capture the screen") }
        var still = 0
        var moved = false
        for tap in 1 ... max(maxTaps, stillTapsForTop) {
            if let error = input.tap(x: Double(point.x), y: Double(point.y), cursorMode: nil) {
                return .failed("The status-bar tap failed: \(error)")
            }
            guard let after = frame() else { return .failed("Could not capture the screen after tap \(tap)") }
            switch SwipeMovement.judge(before: before, after: after, band: band, windowHeight: windowHeight) {
            case .still:
                still += 1
                if still >= stillTapsForTop { return .atTop(taps: tap, moved: moved) }
            case .moved:
                still = 0
                moved = true
            case .unknown:
                return .failed("Could not compare the screen before and after tap \(tap)")
            }
            before = after
        }
        return .notConfirmed(taps: max(maxTaps, stillTapsForTop))
    }
}

extension ScrollToTop.Outcome {
    var toolReply: (text: String, isError: Bool) {
        switch self {
        case .atTop(let taps, true):
            return ("At the top: the list scrolled up, then \(ScrollToTop.stillTapsForTop) status-bar taps "
                + "changed nothing (\(taps) taps)", false)
        case .atTop(let taps, false):
            return ("At the top: \(taps) status-bar taps changed nothing, so the list was already at its "
                + "top, or this screen does not scroll to the top on a status-bar tap", false)
        case .notConfirmed(let taps):
            return ("Not confirmed at the top: the screen was still changing after \(taps) status-bar "
                + "taps (an animated screen, or a very long list)", true)
        case .failed(let message):
            return (message, true)
        }
    }
}

extension MirroirMCP {
    static func registerScrollToTopTool(server: MCPServer, registry: TargetRegistry) {
        server.registerTool(MCPToolDefinition(
            name: "scroll_to_top",
            description: """
                Scroll the current list back to its top with the iOS gesture for it, a tap on \
                the status-bar clock (found by OCR; with no clock on screen nothing is tapped), \
                and check it got there: the top is declared when two taps in a \
                row change nothing. Use it before reading a list from the start (describe_screen \
                with scroll: true reads downward from where the list stands). A screen that does \
                not scroll on a status-bar tap reads as already at its top.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([
                    "max_taps": .object([
                        "type": .string("integer"),
                        "description": .string("Most status-bar taps to send (default: 5)"),
                    ]),
                ]),
            ],
            handler: { args in
                let (ctx, err) = registry.resolveForTool(args)
                guard let ctx else { return err! }
                let maxTaps = args["max_taps"]?.asInt() ?? 5
                guard maxTaps >= ScrollToTop.stillTapsForTop else {
                    return .error("max_taps must be at least \(ScrollToTop.stillTapsForTop)")
                }
                guard let window = ctx.bridge.getWindowInfo()?.size else {
                    return .error("Could not get window info for '\(ctx.name)'")
                }
                let orientation = ctx.bridge.getOrientation()
                let read = { ctx.ocrDescriber.describe(settleTimeoutUs: EnvConfig.frameSettleTimeoutUs) }
                guard let screen = read() else {
                    return .error("Could not read the screen to find the status bar")
                }
                guard let point = ScrollToTop.clockPoint(
                    in: screen.elements, windowHeight: Double(window.height),
                    statusBarZone: ctx.profile.layoutZones(orientation).statusBarZoneFraction) else {
                    return .error("No status-bar clock on screen, so there is nowhere safe to tap. Nothing was "
                        + "tapped. Scroll up with swipe instead (from_y above to_y).")
                }
                let outcome = ScrollToTop.run(
                    point: point,
                    band: ScrollSeeker.band(for: ctx.profile, orientation: orientation),
                    windowHeight: Double(window.height),
                    maxTaps: maxTaps, input: ctx.input, frame: read)
                let reply = outcome.toolReply
                return reply.isError ? .error(reply.text) : .text(reply.text)
            }
        ))
    }
}
