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
// ABOUTME: Builds describe_screen's reply: the element list, the notes on what was or was not read, and the _meta line.
// ABOUTME: Two entry points, one per read: a scrolling read of the whole page and a single screen.

import Foundation
import HelperLib

/// The reply of a `describe_screen` call, from the read it made; the tool
/// handler owns the arguments and the capture, `DescribeScreenFilter` the
/// element lines.
enum DescribeScreenReply {

    /// The reply for a scrolling read of the whole page: page-absolute points,
    /// how the scroll ended, and the last frame unless `omitScreenshot`.
    static func scrolling(
        _ scrollResult: CalibrationScroller.ScrollResult,
        query: String?, textOnly: Bool, omitScreenshot: Bool
    ) -> MCPToolResult {
        var lines = [DescribeScreenFilter.header(
            coordinates: "page-absolute tap coordinates in points",
            elements: scrollResult.elements)]
        let listed = DescribeScreenFilter.matching(query, in: scrollResult.elements)
        lines += DescribeScreenFilter.lines(for: listed, textOnly: textOnly)
        if scrollResult.elements.isEmpty {
            lines.append("(no text detected)")
        } else if let query, listed.isEmpty {
            lines.append(DescribeScreenFilter.noMatchLine(
                query: query, onScreen: scrollResult.elements.count))
        }
        if !scrollResult.unmeasuredJoins.isEmpty {
            lines.append("")
            lines.append(DescribeScreenFilter.unmeasuredJoinsLine(scrollResult.unmeasuredJoins))
        }
        lines.append("")
        lines.append("_meta: scroll_count=\(scrollResult.scrollCount) "
            + "stop_reason=\(scrollResult.stopReason.rawValue) total_offset=\(Int(scrollResult.totalScrollOffset)) element_count=\(scrollResult.elements.count)"
            + " unmeasured_joins=\(scrollResult.unmeasuredJoins.count)"
            + DescribeScreenFilter.sourceCounts(scrollResult.elements, truncated: false))
        let description = lines.joined(separator: "\n")

        let scrollContent: [MCPContent] = omitScreenshot
            ? [.text(description)]
            : [.text(description), .image(scrollResult.screenshotBase64, mimeType: "image/png")]
        return MCPToolResult(content: scrollContent, isError: false)
    }

    /// The reply for one screen: its elements, why text may be missing, the
    /// unlabeled icons and hints, and a note when `pausedTarget` names a
    /// paused target, whose frame shows the interruption.
    static func single(
        _ result: ScreenDescriber.DescribeResult,
        query: String?, textOnly: Bool, omitScreenshot: Bool, pausedTarget: String?
    ) -> MCPToolResult {
        var lines = [DescribeScreenFilter.header(
            coordinates: "tap coordinates in points", elements: result.elements)]
        let listed = DescribeScreenFilter.matching(query, in: result.elements)
        lines += DescribeScreenFilter.lines(for: listed, textOnly: textOnly)
        if let query, listed.isEmpty, !result.elements.isEmpty {
            lines.append(DescribeScreenFilter.noMatchLine(
                query: query, onScreen: result.elements.count))
        }
        if let failure = result.ocrFailure {
            // Never report a broken engine as a blank screen: the two
            // look identical in the element list and only one of them
            // means the screen is actually empty.
            lines.append("(OCR FAILED — text recognition did not run: \(failure))")
            lines.append("Any icons and hints below come from the non-OCR path; "
                + "the text layer is missing, not empty.")
        } else if result.screenBlank {
            lines.append("(SCREEN BLANK — the frame is a uniform fill with no text or "
                + "icons: the device is transitioning (rotation, launch, scene change). "
                + "Describe again once the screen has drawn.)")
        } else if result.elements.isEmpty {
            lines.append("(no text detected)")
        }
        if let failure = result.treeFailure {
            lines.append("(accessibility tree not readable: \(failure); every element "
                + "is read from pixels)")
        }
        if !result.icons.isEmpty, query == nil {
            lines.append("")
            lines.append("Unlabeled icons (estimated positions):")
            for icon in result.icons.sorted(by: { $0.tapX < $1.tapX }) {
                lines.append("- Icon at (\(Int(icon.tapX)), \(Int(icon.tapY))), ~\(Int(icon.estimatedSize))x\(Int(icon.estimatedSize))pt")
            }
        }
        if !result.hints.isEmpty {
            lines.append("")
            lines.append("Hints:")
            for hint in result.hints {
                lines.append("- \(hint)")
            }
        }
        if let pausedTarget {
            lines.append("")
            lines.append("Note: '\(pausedTarget)' is paused, so this frame shows the "
                + "interruption, not the app. Nothing was pressed to resume it: describe_screen "
                + "only reads. An input action presses the window's own Connect, Resume or Try Again "
                + "button first; a Mac password or Touch ID prompt is left for the user.")
        }
        lines.append("")
        lines.append("_meta: ocr_time_ms=\(result.ocrTimeMs) "
            + "recognition_level=\(result.textReading?.level.rawValue ?? EnvConfig.ocrRecognitionLevel) "
            + "element_count=\(result.elements.count)"
            + DescribeScreenFilter.sourceCounts(result.elements, truncated: result.treeTruncated)
            + (result.textReading?.fallback.map { " ocr_fallback=\"\($0)\"" } ?? "")
            + (result.ocrFailure == nil ? "" : " ocr_status=failed")
            + (result.screenBlank ? " screen_blank=true" : "")
            + (result.visionUsage.map {
                " vision_prompt_tokens=\($0.promptTokens)"
                    + " vision_completion_tokens=\($0.completionTokens)"
                    + " vision_total_tokens=\($0.totalTokens)"
            } ?? ""))
        let description = lines.joined(separator: "\n")

        let content: [MCPContent] = omitScreenshot
            ? [.text(description)]
            : [.text(description), .image(result.screenshotBase64, mimeType: "image/png")]
        return MCPToolResult(content: content, isError: false)
    }
}
