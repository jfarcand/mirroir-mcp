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
// ABOUTME: One row of the owner's list, for a share that is live, over but not saved, or over.
// ABOUTME: Only a row with something left to end has a button.

import Foundation

struct OwnerShareRow {
    let markup: String

    private typealias Context = OwnerPageContext
    /// An end time this near stands out.
    private static let soonSeconds: TimeInterval = 3_600

    // MARK: - Live

    static func live(_ share: SharedWith, _ context: OwnerPageContext) -> OwnerShareRow {
        if case .endNotSaved(let at) = share.state { return notSaved(share, at, context) }
        let state = State(share, context)
        let name = "<a class=\"name\" href=\"\(context.address(of: share.id))\">\(OwnerPages.escape(share.name))</a>"
        let left = share.endsAt.timeIntervalSince(context.clock.now)
        let until = left < soonSeconds
            ? "<span class=\"soon\">\(context.cell(share.endsAt))</span>" + Context.small("In " + SharingText.span(Int(left)), "left")
            : context.cell(share.endsAt)
        let end = context.button(.end(share.id), "End", style: "danger small", label: "End the share of \(share.name)",
                                 what: Context.whatEndDoes(share.name))
        return OwnerShareRow(markup: "<tr\(state.isIdle ? " class=\"idle\"" : "")>" + Context.cell("Who", name)
            + Context.cell("Now", state.markup + Context.small(state.detail)
                + warnings(share, context).map { Context.small($0, "warn") }.joined())
            + Context.cell("Until", until) + Context.pageOpen(share.figures)
            + "<td class=\"row-actions-cell\">\(end)</td></tr>")
    }

    /// What a live share is doing now.
    struct State {
        let style: String
        let text: String
        let detail: String
        let isIdle: Bool

        var markup: String { "<span class=\"status\(style)\">\(text)</span>" }

        init(_ share: SharedWith, _ context: OwnerPageContext) {
            text = SharingText.state(share)
            switch share.state {
            case .watching(let since):
                (style, detail, isIdle) = (" on", "Since " + context.brief(since), false)
            case .endNotSaved(let at):
                (style, detail, isIdle) = (" wait", "Ended " + context.brief(at, seconds: true), false)
            case .notWatching where share.waiting != nil:
                (style, detail, isIdle) = (" wait", "Let them in with mirroir on your Mac", false)
            case .notWatching where share.needsNewLink:
                (style, detail, isIdle) = (" wait", Self.trouble(share.trouble, context), false)
            case .notWatching(let lastSeen):
                let never = share.admittedAt == nil ? "Never let in" : "Let in, never watched"
                (style, detail, isIdle) = ("", lastSeen.map { "Last seen " + context.brief($0) } ?? never, true)
            }
        }

        private static func trouble(_ trouble: GuestTrouble?, _ context: OwnerPageContext) -> String {
            switch trouble {
            case .twoBrowsers(let browsers):
                return "Two browsers opened it" + (browsers.map(\.since).max().map { ", " + context.brief($0) } ?? "")
            case .tooManyWrongCodes: return "Too many wrong codes"
            case .refused: return "You refused the browser that asked"
            case nil: return "The last one lets nobody in any more"
            }
        }
    }

    /// What happened in the last day that the owner should know of.
    private static func warnings(_ share: SharedWith, _ context: OwnerPageContext) -> [String] {
        let (figures, now) = (share.figures, context.clock.now)
        let isRecent = { (date: Date) in now.timeIntervalSince(date) < 24 * 3_600 }
        var lines: [String] = []
        if let last = figures.lastRefusedAt, isRecent(last) {
            let (one, many) = figures.wrongCodes == figures.refused ? ("wrong code", "wrong codes") : ("refused attempt", "refused attempts")
            lines.append(SharingText.count(figures.refused, one, many) + ", " + context.brief(last))
        }
        if let taken = figures.takenOverAt, isRecent(taken) { lines.append("Another connection took over, " + context.brief(taken)) }
        return lines
    }

    // MARK: - Over

    private static func notSaved(_ share: SharedWith, _ at: Date, _ context: OwnerPageContext) -> OwnerShareRow {
        let again = context.button(.end(share.id), "End again", style: "danger small",
                                   label: "End the share of \(share.name) again", what: "Tries again to save the end.")
        let result = "<strong>Ended \(context.brief(at, seconds: true)), not saved</strong><small>After a restart, "
            + "\(OwnerPages.escape(share.name)) could come back. <a href=\"#repair\">What to do</a></small>"
        return over(share.id, "unsaved", share.name, result, endsAt: share.endsAt, share.figures, action: again, context)
    }

    static func ended(_ share: EndedShare, _ context: OwnerPageContext) -> OwnerShareRow {
        let end = context.view.ends[share.id]
        let at = (share.ending.isAbout ? "about " : "") + context.brief(share.ending.at, seconds: !share.ending.isAbout)
        let isAlready = end?.wasOver == true
        let result = "<strong>\(isAlready ? "Already ended" : "Ended") \(at)</strong>"
            + Context.small(end.map { detail($0, share, context) } ?? Context.how(share.ending.cause))
        return over(share.id, "done", share.name, result, endsAt: share.endsAt, share.figures, action: "", context)
    }

    private static func detail(_ end: OwnerView.RowEnd, _ share: EndedShare, _ context: OwnerPageContext) -> String {
        if end.wasOver { return Context.how(share.ending.cause) + ". Nothing changed now." }
        if end.wasWatching, context.closing.contains(share.id) { return "The connection is still closing" }
        let what = end.wasWatching ? "Disconnected" : "Was not watching"
        // After an End of them all, the notice above says the rest.
        guard context.view.last?.asked != nil, context.view.last?.result.outcome != .everyoneEnded else { return what }
        return what + (end.hadBrowser ? ". Their link and browser are refused." : ". Their link is refused.")
    }

    private static func over(_ id: ShareID, _ style: String, _ name: String, _ result: String, endsAt: Date,
                             _ figures: ShareFigures, action: String, _ context: OwnerPageContext) -> OwnerShareRow {
        // The answer to the last End takes the focus; with a notice above, the notice does.
        let isAnswer = context.view.last?.asked == id && context.view.last?.result.outcome != .everyoneEnded
        let anchor = isAnswer ? " id=\"\(Context.resultAnchor)\" tabindex=\"-1\"" : ""
        return OwnerShareRow(markup: "<tr class=\"\(style)\">"
            + Context.cell("Who", "<span class=\"name\">\(OwnerPages.escape(name))</span>")
            + Context.cell("Now", "<div class=\"result\"\(anchor)>\(result)</div>")
            + Context.cell("Until", Context.small("Was " + context.clock.text(endsAt))) + Context.pageOpen(figures)
            + "<td class=\"row-actions-cell\">\(action)</td></tr>")
    }
}
