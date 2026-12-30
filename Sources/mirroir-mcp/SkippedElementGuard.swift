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
// ABOUTME: Refuses a live tap on an element whose text the owner's skipElements names, such as "Delete Account".
// ABOUTME: It reads text only: a control that shows none, like a bare trash icon, cannot be recognized.

import CoreGraphics
import Foundation
import HelperLib

/// Finds the text a tap lands on and checks it against `skipElements` in
/// `permissions.json`. The explorer's built-in patterns are not used here: an
/// agent asked to delete something may, unless the owner listed it.
///
/// Distances are shares of the window, because the mirrored window is resized
/// freely (212 to 410 points wide have been measured).
enum SkippedElementGuard {

    /// Half the height of a list row or a button: how far above or below its text a tap still presses it.
    static let rowHalfHeight = 0.027

    /// How far above its caption an icon button reaches.
    static let captionReach = 0.065

    /// How far to each side of its caption's center an icon button reaches.
    static let captionHalfWidth = 0.1

    /// The patterns that apply to the call running now: none for the live
    /// viewer, where a person taps by hand.
    static func patterns(_ policy: PermissionPolicy) -> [String] {
        ToolCaller.current == .viewer ? [] : policy.skipElements
    }

    /// The refusal for a tap at `point` on the screen `elements` show, or nil.
    static func refusal(
        at point: CGPoint, elements: [TapPoint], windowSize: CGSize, patterns: [String]
    ) -> String? {
        guard !patterns.isEmpty, let element = element(at: point, elements: elements, windowSize: windowSize),
              let pattern = SkipPatternMatcher(patterns).firstMatch(in: element.text) else { return nil }
        return "The tap at (\(Int(point.x)), \(Int(point.y))) lands on '\(element.text)', which the entry "
            + "'\(pattern)' of skipElements in \(PermissionPolicy.configPath) keeps from being tapped. No input was sent. " + AgentInstruction.userDecides
    }

    /// The text a tap at `point` presses: the nearest on its own row, which is
    /// pressed across its whole width; else the caption right under it.
    static func element(at point: CGPoint, elements: [TapPoint], windowSize: CGSize) -> TapPoint? {
        let texts = elements.filter { $0.text != CoreMLElementDetector.iconLabel }
        let x = Double(point.x), y = Double(point.y)
        let row = texts.filter { abs($0.tapY - y) <= rowHalfHeight * windowSize.height }
        if let nearest = row.min(by: { distance(x, y, $0) < distance(x, y, $1) }) { return nearest }
        return texts
            .filter { $0.tapY > y && $0.tapY - y <= captionReach * windowSize.height
                && abs($0.tapX - x) <= captionHalfWidth * windowSize.width }
            .min { distance(x, y, $0) < distance(x, y, $1) }
    }

    /// From a point to the nearest edge of `element`'s text, or to its center when its width was not measured.
    private static func distance(_ x: Double, _ y: Double, _ element: TapPoint) -> Double {
        hypot(max(0, abs(element.tapX - x) - (element.width ?? 0) / 2), element.tapY - y)
    }
}
