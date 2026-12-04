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
// ABOUTME: Narrows describe_screen's element list to what the agent asked for: text matching a query, with or without coordinates.
// ABOUTME: Pure transformation over OCR elements; the tool handler owns capture, DescribeScreenReply the rest of the reply.

import Foundation
import HelperLib

/// The part of a describe_screen reply that lists elements. An agent that
/// only needs one value ("the price", "the temperature") passes `query` and
/// reads a line or two instead of the whole screen; `textOnly` drops the
/// coordinates when it only reads.
enum DescribeScreenFilter {

    /// The elements whose text contains `query`, ignoring case and accents, in
    /// reading order. Every element when `query` is nil or blank.
    static func matching(_ query: String?, in elements: [TapPoint]) -> [TapPoint] {
        let sorted = elements.sorted { $0.tapY < $1.tapY }
        guard let needle = query.map(fold), !needle.isEmpty else { return sorted }
        return sorted.filter { fold($0.text).contains(needle) }
    }

    /// The mark on an element whose text the accessibility tree reported.
    static let treeMark = "[tree]"

    /// One line per element: its quoted text, then its tap point unless
    /// `textOnly`, then `treeMark` when the text is exact. A pixel-read
    /// element carries no mark, so a screen with no tree text reads as before.
    static func lines(for elements: [TapPoint], textOnly: Bool) -> [String] {
        elements.map { element in
            let line = textOnly
                ? "- \"\(element.text)\""
                : "- \"\(element.text)\" at (\(Int(element.tapX)), \(Int(element.tapY)))"
            return element.source == .tree ? "\(line) \(treeMark)" : line
        }
    }

    /// The first line of the element list. It explains the tree mark only
    /// when an element carries it. `coordinates` says which points are listed.
    static func header(coordinates: String, elements: [TapPoint]) -> String {
        guard elements.contains(where: { $0.source == .tree }) else {
            return "Screen elements (\(coordinates)):"
        }
        return "Screen elements (\(coordinates); \(treeMark) = exact text from the macOS "
            + "accessibility tree, unmarked = read from pixels, may misread):"
    }

    /// The `_meta` fields that count elements by source, when any is exact.
    static func sourceCounts(_ elements: [TapPoint], truncated: Bool) -> String {
        let tree = elements.filter { $0.source == .tree }.count
        guard tree > 0 || truncated else { return "" }
        return " tree_count=\(tree) pixel_count=\(elements.count - tree)"
            + (truncated ? " tree_truncated=true" : "")
    }

    /// The line saying a query matched nothing, naming how much the screen held,
    /// so an empty answer is never mistaken for an empty screen.
    static func noMatchLine(query: String, onScreen count: Int) -> String {
        "(no element matches \"\(query)\"; \(count) element(s) on screen. "
            + "Describe again without query to see them.)"
    }

    /// The warning a full-page read carries when some pages were joined on an
    /// estimated scroll distance: rows near those joins may be missing or repeated.
    static func unmeasuredJoinsLine(_ scrolls: [Int]) -> String {
        "(warning: the distance of scroll(s) \(scrolls.map(String.init).joined(separator: ", ")) could not be "
            + "measured from text the pages share, so those pages were joined on an estimate: rows around "
            + "them may be missing or repeated. Check those rows with scroll_to before relying on them.)"
    }

    private static func fold(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
