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
// ABOUTME: What every page of a signed-in owner is drawn from, and the words and cells the list and a share's page have in common.
// ABOUTME: Pure. Text stays text until a cell is written; then it is escaped.

import Foundation
import HelperLib

struct OwnerPageContext: Sendable {

    /// Where the answer to an End is on the page; the address of the answer names it, so the browser goes there.
    static let resultAnchor = "result"

    let session: OwnerSession
    let mac: OwnerMac
    let view: OwnerView
    let clock: SharingText.Clock
    /// How many days the Mac keeps what it writes down.
    let keptDays: Int
    /// Shares over whose connection is not closed yet.
    let closing: Set<ShareID>
    /// Another site's page opened this one, and can have put it under the owner's pointer: it has no
    /// button that does anything, only the way to load it again with them. A closed panel would not
    /// do, since an address can open one.
    let isFromAnotherSite: Bool

    /// The button for `action`, or nothing on a page another site opened.
    func button(_ action: OwnerForm, _ text: String, style: String, label: String? = nil) -> String {
        isFromAnotherSite ? ""
            : OwnerPages.form(action, session: session, view: view.id, button: text, style: style, label: label)
    }

    /// On a page another site opened, the way to the page at `address` with its buttons.
    func showButtons(at address: String) -> String {
        isFromAnotherSite ? "<a class=\"button danger\" href=\"\(address)\">Show the End buttons</a>" : ""
    }

    // MARK: - Addresses

    func listAddress() -> String { OwnerPagePath.sharing + "?\(OwnerForm.viewField)=\(view.id)" }

    func address(of share: ShareID) -> String {
        listAddress() + "&amp;\(OwnerForm.shareField)=\(share.description)"
    }

    // MARK: - Times

    /// "Today, 22:20", to begin a cell.
    func cell(_ date: Date) -> String { Self.capitalized(clock.text(date)) }

    /// "14:31" for today, and the day too for another.
    func brief(_ date: Date, seconds: Bool = false) -> String {
        let (text, today) = (clock.text(date, seconds: seconds), "today, ")
        return text.hasPrefix(today) ? String(text.dropFirst(today.count)) : text
    }

    /// The time of `date`, with its day when that is not the day of `start`.
    func time(_ date: Date, after start: Date) -> String {
        let (text, day) = (clock.text(date), clock.text(start).components(separatedBy: ", ")[0] + ", ")
        return text.hasPrefix(day) ? String(text.dropFirst(day.count)) : text
    }

    static func capitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    /// The heading's line: when the page was made, and the way to make it again at `address`.
    func asOf(reload address: String) -> String {
        """
        <div class="asof"><p class="summary">As of \(brief(clock.now, seconds: true)), this Mac&rsquo;s time</p>\
        <a class="button secondary small" href="\(address)">Reload</a></div>
        """
    }

    // MARK: - People

    /// "Robin", "Robin and Nina", or "Robin and 2 others". Text.
    static func people(_ names: [String]) -> String {
        switch names.count {
        case 0: return "Nobody"
        case 1: return names[0]
        case 2: return names[0] + " and " + names[1]
        default: return names[0] + " and \(names.count - 1) others"
        }
    }

    static func isOrAre(_ names: [String]) -> String { names.count > 1 ? "are" : "is" }
    static func wasOrWere(_ names: [String]) -> String { names.count > 1 ? "were" : "was" }

    // MARK: - Ends

    /// How a share ended, to begin a cell.
    static func how(_ cause: ShareEnding.Cause) -> String {
        switch cause {
        case .mac: return "On your Mac"
        case .page: return "From this page"
        case .time: return "Reached its end time"
        case .listRemoved: return "With the list of shares"
        case .unknown: return "Not recorded"
        }
    }

    // MARK: - Cells

    static func small(_ text: String, _ style: String = "") -> String {
        "<small" + (style.isEmpty ? "" : " class=\"\(style)\"") + ">\(OwnerPages.escape(text))</small>"
    }

    /// One cell. `markup` is markup.
    static func cell(_ label: String, _ markup: String, number: Bool = false) -> String {
        "<td data-label=\"\(label)\"\(number ? " class=\"num\"" : "")>\(markup)</td>"
    }

    static func pageOpen(_ figures: ShareFigures) -> String {
        guard figures.visits > 0 else { return cell("Page open for", small("Never watched", "never"), number: true) }
        return cell("Page open for", SharingText.span(figures.seconds)
            + small(SharingText.count(figures.visits, "visit", "visits")), number: true)
    }

    static func head(_ columns: [(String, isNumber: Bool)], actions: Bool = false) -> String {
        "<thead><tr>" + columns.map { "<th scope=\"col\"\($0.isNumber ? " class=\"num\"" : "")>\($0.0)</th>" }.joined()
            + (actions ? "<th scope=\"col\"><span class=\"visually-hidden\">Actions</span></th>" : "") + "</tr></thead>"
    }
}
