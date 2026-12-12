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
// ABOUTME: Whether a swipe moved the screen: reads before and after, compared on the text in the scrolling band.
// ABOUTME: A swipe that moved nothing is sent once more; a second still swipe is reported, not called a success.

import Foundation
import HelperLib

/// What a swipe did to the screen, judged from settled reads taken before
/// and after it (pure transformation over the reads).
enum SwipeMovement: Equatable {
    /// The content in the band changed.
    case moved
    /// The band shows the same picture: the content is at its end, does not
    /// scroll that way, or the gesture was dropped.
    case still
    /// No comparison: a frame could not be captured or decoded.
    case unknown

    /// Share of changed pixels in the band at which the screen counts as
    /// moved. A scroll indicator flashing over still content changes well
    /// under 1%; a scroll of a few rows changes far more.
    static let movedShare: Double = 0.01

    /// Half the height of the band a horizontal swipe is judged on, as a
    /// fraction of the window height. A horizontal swipe moves one row (a
    /// carousel, a row of chips): judged on the whole screen, the static text
    /// above and below that row outweighs the row that moved.
    static let horizontalRowHalfHeight: Double = 0.1

    /// The band a swipe from (`fromX`, `fromY`) to (`toX`, `toY`) is judged on:
    /// for a mostly horizontal swipe, the row around its height within
    /// `content`; otherwise `content` itself.
    static func band(fromX: Double, fromY: Double, toX: Double, toY: Double,
                     windowHeight: Double, content: ClosedRange<Double>) -> ClosedRange<Double> {
        guard windowHeight > 0, isHorizontal(fromX: fromX, fromY: fromY, toX: toX, toY: toY) else { return content }
        let rowY = (fromY + toY) / 2 / windowHeight
        let low = max(content.lowerBound, rowY - horizontalRowHalfHeight)
        let high = min(content.upperBound, rowY + horizontalRowHalfHeight)
        return low < high ? low ... high : content
    }

    /// Whether a swipe from (`fromX`, `fromY`) to (`toX`, `toY`) is mostly horizontal.
    static func isHorizontal(fromX: Double, fromY: Double, toX: Double, toY: Double) -> Bool {
        abs(toX - fromX) > abs(toY - fromY)
    }

    /// Judged on the text in the band when either read has some: the text in
    /// place means still, even while the pixels change (an autoplaying card, a
    /// video, an animated banner). With no text at all, on the pixels.
    static func judge(before: ScreenDescriber.DescribeResult?, after: ScreenDescriber.DescribeResult?,
                      band: ClosedRange<Double>, windowHeight: Double) -> SwipeMovement {
        guard let before, let after, before.ocrFailure == nil, after.ocrFailure == nil else { return .unknown }
        let old = ScrollSeeker.contentTexts(before.elements, windowHeight: windowHeight, band: band)
        let new = ScrollSeeker.contentTexts(after.elements, windowHeight: windowHeight, band: band)
        if !old.isEmpty || !new.isEmpty {
            // Out of the smaller read: text only one read has (OCR noise off a
            // card's artwork, in a narrow row band) is not movement, while a
            // real move leaves next to nothing of either read in place.
            let smaller = min(old.count, new.count)
            guard smaller > 0 else { return .moved }
            let inPlace = ScrollSeeker.countInPlace(old, new, tolerance: EnvConfig.scrollUnchangedPositionTolerance)
            return Double(inPlace) / Double(smaller) >= EnvConfig.scrollUnchangedTextShare ? .still : .moved
        }
        return judge(before: Data(base64Encoded: before.screenshotBase64),
                     after: Data(base64Encoded: after.screenshotBase64), band: band)
    }

    static func judge(before: Data?, after: Data?, band: ClosedRange<Double>) -> SwipeMovement {
        guard let before, let after,
              let share = FrameFingerprint.changedShare(before, after, band: band) else { return .unknown }
        return share >= movedShare ? .moved : .still
    }
}

extension MirroirMCP {

    /// Send `swipe` over `durationMs` and check that it moved the screen. A
    /// swipe that moved nothing is sent once more, since a gesture can be
    /// dropped; when that one moves nothing either, the reply says so instead
    /// of plain success. The second goes through HID (`SwipeRoute.hidOnly`),
    /// since a window-addressed swipe can miss a mirror that is not the front
    /// app. A horizontal swipe slower than a flick is sent again as a flick: a
    /// carousel of full-width cards pages only on one, and a slow swipe across
    /// it springs back. Returns the reply, or the swipe's own error.
    static func swipeCheckingMovement(
        ctx: TargetContext, from: (x: Double, y: Double), to: (x: Double, y: Double),
        durationMs: Int, reply: String, swipe: (Int) -> String?
    ) -> MCPToolResult {
        let height = Double(ctx.bridge.getWindowInfo()?.size.height ?? 0)
        let band = SwipeMovement.band(
            fromX: from.x, fromY: from.y, toX: to.x, toY: to.y, windowHeight: height,
            content: ScrollSeeker.band(for: ctx.profile, orientation: ctx.bridge.getOrientation()))
        let horizontal = SwipeMovement.isHorizontal(fromX: from.x, fromY: from.y, toX: to.x, toY: to.y)
        let read = { ctx.ocrDescriber.describe(settleTimeoutUs: EnvConfig.frameSettleTimeoutUs) }
        let judge = { SwipeMovement.judge(before: $0, after: $1, band: band, windowHeight: height) }
        let before = height > 0 ? read() : nil
        if let error = swipe(durationMs) { return .error(error) }
        var after = before == nil ? nil : read()
        let first = judge(before, after)
        guard first == .still else { return .text(reply) }
        let flickMs = SwipeGestureProfile.flickDurationMs(distance: hypot(to.x - from.x, to.y - from.y))
        let asFlick = horizontal && durationMs > flickMs
        let again = asFlick ? flickMs : durationMs
        DebugLog.log("swipe", "the screen did not move; sending the swipe once more"
            + (asFlick ? " as a \(flickMs) ms flick" : ""))
        if let error = SwipeRoute.$hidOnly.withValue(true, operation: { swipe(again) }) { return .error(error) }
        after = read()
        let resent = asFlick ? "was sent again as a flick, which a paging row needs" : "was sent again"
        switch judge(before, after) {
        case .moved:
            return .text(reply + " (the first swipe moved nothing and \(resent); the second moved the screen)")
        case .still:
            return .text(reply + ", but the screen did not move, also after a second swipe"
                + (asFlick ? " sent as a flick" : "") + ": the content is at "
                + "its end, does not scroll that way, or the gesture is not reaching it")
        case .unknown:
            return .text(reply + " (the first swipe moved nothing and \(resent))")
        }
    }
}
