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
// ABOUTME: The owner's list: who is watching, who waits, what ended, and which browsers are signed in.
// ABOUTME: The rows are the view's, so that a share ended here stays in its place and carries the proof.

import Foundation
import HelperLib

struct OwnerListPage {
    let list: SharingList
    let browsers: [OwnerBrowser]
    let hasPicture: Bool
    let context: OwnerPageContext

    private typealias Context = OwnerPageContext

    private var live: [SharedWith] {
        list.shares.filter { if case .endNotSaved = $0.state { false } else { true } }
    }
    private var unsaved: [SharedWith] {
        list.shares.filter { if case .endNotSaved = $0.state { true } else { false } }
    }
    private var watching: [String] {
        live.compactMap { if case .watching = $0.state { $0.name } else { nil } }
    }
    private var rows: [OwnerShareRow] {
        let shares = Dictionary(list.shares.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ended = Dictionary(list.ended.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return context.view.rows.compactMap { id in
            shares[id].map { .live($0, context) } ?? ended[id].map { .ended($0, context) }
        }
    }

    var response: HTTPResponse {
        let back = context.mac.relay.map {
            "<a class=\"back\" href=\"\(OwnerPages.escape($0.url))\">Your Macs on \(OwnerPages.escape($0.host))</a>"
        } ?? ""
        let rows = self.rows
        let body = header + notices(rows) + table(rows) + endedTable(rows) + (rows.isEmpty ? howToStart : elsewhere)
            + browserList
        return OwnerPages.console(title: title(rows), back: back, body: body, context)
    }

    // MARK: - The answer first

    /// The last End made from this page, while the list still is as it left it.
    private var last: (end: OwnerView.LastEnd, outcome: ShareEndResult.Outcome)? {
        guard let last = context.view.last else { return nil }
        // Somebody was given a new share since.
        if last.asked == nil || last.result.outcome == .everyoneEnded, !live.isEmpty { return nil }
        let isSavedSince = last.asked.map { id in !unsaved.contains { $0.id == id } } ?? (unsaved.isEmpty && !list.isUnreadable)
        return (last, last.result.outcome == .notSaved && isSavedSince ? .ended : last.result.outcome)
    }

    private var heading: String {
        if list.isUnreadable || !hasPicture, list.isUnreadable || !list.shares.isEmpty { return "Nobody can watch now" }
        if live.isEmpty, unsaved.isEmpty, let last {
            if last.outcome == .everyoneEnded { return "Everyone\u{2019}s share ended" }
            if last.end.asked == nil { return "All sharing is stopped" }
        }
        if context.view.rows.isEmpty { return "You are not sharing this iPhone" }
        return "\(Context.people(watching)) \(Context.isOrAre(watching)) watching"
    }

    private func title(_ rows: [OwnerShareRow]) -> String {
        if let last {
            let name = last.end.result.shares.first { $0.id == last.end.asked }?.name
            switch (last.outcome, name) {
            case (.everyoneEnded, _): return "Everyone\u{2019}s share ended - Sharing"
            case (.ended, let name?): return "\(name)\u{2019}s share ended - Sharing"
            case (.notSaved, let name?): return "\(name)\u{2019}s share ended, not saved - Sharing"
            case (.alreadyEnded, let name?): return "\(name)\u{2019}s share had already ended - Sharing"
            case (.notSaved, nil): return "Sharing stopped, not saved - Sharing"
            case (.ended, nil), (.alreadyEnded, nil): return "All sharing stopped - \(context.mac.name)"
            }
        }
        if list.isUnreadable { return "Sharing cannot be read - \(context.mac.name)" }
        if rows.isEmpty { return "No shares - \(context.mac.name)" }
        return hasPicture ? "Sharing - \(context.mac.name)" : "Live view off - Sharing"
    }

    private var header: String {
        "<div class=\"page-head\"><div class=\"title-line\"><h1>\(OwnerPages.escape(heading))</h1>"
            + context.asOf(reload: OwnerPagePath.sharing) + "</div>" + stopAll + "</div>"
    }

    private var stopAll: String {
        guard !list.shares.isEmpty || list.isUnreadable else { return "" }
        guard !context.isFromAnotherSite else { return context.showButtons(at: context.listAddress()) }
        let count = SharingText.count(list.shares.count, "share", "shares")
        let cuts = watching.isEmpty ? "" : " and disconnects \(Context.people(watching))"
        let what = list.shares.isEmpty ? "Removes the list that cannot be read." : "Ends \(count)\(cuts)."
        return """
            <details class="pop"><summary class="button danger">Stop all sharing</summary><div class="pop-panel">\
            <p class="hint">\(OwnerPages.escape(what)) Each person will need a new link.</p>\
            \(OwnerPages.form(.stopAll, session: context.session, view: context.view.id, button: "Stop all sharing",
                              style: "danger small"))</div></details>
            """
    }

    // MARK: - Notices

    private func notices(_ rows: [OwnerShareRow]) -> String {
        var notices = lastEnd
        if list.isUnreadable {
            notices += Self.unreadable
        } else if !hasPicture, !list.shares.isEmpty {
            notices += """
                <div class="notice warning"><strong>The live view is off on this Mac.</strong> Shares that have not ended work \
                again when it is turned on. You can end them here.</div>
                """
        }
        return notices
    }

    static let unreadable = """
        <div class="notice error"><strong>This Mac cannot read its list of shares.</strong> Nobody can watch until it can. Stop \
        all sharing removes the list; then share again on your Mac.</div>
        """

    /// What ending every share did. What ending one did is in its row.
    private var lastEnd: String {
        guard let (last, outcome) = last else { return "" }
        let over = last.result.shares + last.result.others
        let cut = over.filter { context.view.ends[$0.id]?.wasWatching == true }.map(\.name)
        let gone = cut.isEmpty ? "" : " \(Context.people(cut)) \(Context.wasOrWere(cut)) disconnected."
        let closing = over.contains { context.closing.contains($0.id) } ? " The connection is still closing." : ""
        let at = (over.map(\.ending.at).max()).map { " at " + context.brief($0, seconds: true) } ?? ""
        func notice(_ style: String, _ strong: String, _ rest: String) -> String {
            "<div class=\"notice \(style)\" id=\"\(Context.resultAnchor)\" tabindex=\"-1\" role=\"alert\"><strong>"
                + OwnerPages.escape(strong) + "</strong>" + OwnerPages.escape(rest) + "</div>"
        }
        switch outcome {
        case .everyoneEnded:
            let name = last.result.shares.first { $0.id == last.asked }?.name
            return notice("warning", "Everyone\u{2019}s share ended\(at)\(name.map { ", not only \($0)\u{2019}s" } ?? "").",
                          last.result.wasUnreadable
                              ? " This Mac could not read its list of shares, so it removed it.\(gone)\(closing) Share again on "
                                  + "your Mac: each person needs a new link."
                              : " This Mac could not save the end\(name.map { " of \($0)\u{2019}s share" } ?? ""), so it removed "
                                  + "the list of shares.\(gone)\(closing) Check that the Mac\u{2019}s disk is not full, then share "
                                  + "again there: each person needs a new link.")
        case .ended where last.asked == nil, .alreadyEnded where last.asked == nil:
            let ended = over.isEmpty ? "Nothing was shared." : SharingText.count(over.count, "share", "shares") + " ended\(at)."
            return notice("success", ended, "\(gone)\(closing) Nobody can join until you share again on your Mac.")
        case .notSaved where last.asked == nil:
            return notice("error", "Every share ended\(at), but this Mac could not save it.",
                          "\(gone)\(closing) Nobody can watch while mirroir runs. " + (unsaved.isEmpty
                              ? "On your Mac, make sure ~/.mirroir-mcp/sharing can be written, then stop all sharing again."
                              : "What to do is below the list."))
        case .ended, .alreadyEnded, .notSaved: return ""
        }
    }

    /// Below the list, so that it moves no button.
    private var repair: String {
        guard !unsaved.isEmpty else { return "" }
        let names = unsaved.map(\.name)
        let who = Context.people(names)
        return "<div class=\"notice error after\" id=\"repair\" role=\"alert\"><strong>"
            + OwnerPages.escape(names.count == 1 ? "\(who)\u{2019}s share ended, but this Mac could not save it."
                                : "\(names.count) shares ended, but this Mac could not save it.")
            + "</strong> " + OwnerPages.escape("\(who) \(Context.isOrAre(names)) refused while mirroir runs. After a restart, "
                                               + "\(who) could come back.")
            + " On your Mac, make sure <code>~/.mirroir-mcp/sharing</code> can be written, then press End again.</div>"
    }

    // MARK: - Tables

    private func table(_ rows: [OwnerShareRow]) -> String {
        guard !rows.isEmpty else { return "" }
        let head = Context.head([("Who", false), ("Now", false), ("Until", false), ("Page open for", true)], actions: true)
        let hint = live.isEmpty ? "" : "<p class=\"hint\">\(SharingText.whatTheySee)</p>"
        return "<table class=\"table requests\">\(head)<tbody>" + rows.map(\.markup).joined() + "</tbody></table>" + repair + hint
    }

    private func endedTable(_ rows: [OwnerShareRow]) -> String {
        let shown = Set(context.view.rows)
        let ended = list.ended.filter { !shown.contains($0.id) }
        guard !ended.isEmpty else { return "" }
        let head = Context.head([("Who", false), ("Ended", false), ("How", false), ("Refused attempts", true), ("Page open for", true)])
        let lines = ended.map { share -> String in
            let refused = share.figures.refused == 0 ? Context.small("None", "never")
                : String(share.figures.refused) + (share.figures.lastRefusedAt.map { Context.small("Last: " + context.clock.text($0)) } ?? "")
            return "<tr>" + Context.cell("Who", OwnerPages.escape(share.name))
                + Context.cell("Ended", (share.ending.isAbout ? "About " + context.clock.text(share.ending.at) : context.cell(share.ending.at)))
                + Context.cell("How", Context.how(share.ending.cause))
                + Context.cell("Refused attempts", refused, number: true) + Context.pageOpen(share.figures) + "</tr>"
        }
        let most = TimingConstants.sharingMaxEndedShown
        let isCut = list.ended.count == most ? " Only the last \(most) are shown." : ""
        return """
            <div class="page-head section"><h2>Ended</h2><p class="summary">Kept \(context.keptDays) days on this Mac, then \
            deleted</p></div><table class="table ended">\(head)<tbody>\(lines.joined())</tbody></table>\
            <p class="hint">Refused attempts are wrong codes, and tries with the link or the browser after the share ended.\(isCut)</p>
            """
    }

    // MARK: - What the Mac does

    private var howToStart: String {
        """
        <p class="about">Sharing lets one person you name watch it in their browser, until a time you choose. You start it on \
        your Mac:</p><ol class="steps"><li>Open mirroir in the menu bar and choose Share this iPhone. It lasts \
        \(TimingConstants.sharingDefaultLifetimeSeconds / 3_600) hours unless you say otherwise, \(Self.mostDays) days at most.\
        </li><li>Send that person the link.</li><li>Call them. They tell you the mark on their page, and you read them the code \
        your Mac shows.</li></ol><p class="hint">They see everything on the screen, messages and codes included. They cannot \
        tap or type.</p>
        """
    }

    static let mostDays = TimingConstants.sharingMaxLifetimeSeconds / 86_400

    private var elsewhere: String {
        """
        <h2>Share with someone else</h2><p class="about">Open mirroir in your Mac&rsquo;s menu bar and choose Share this iPhone. \
        More time and a new link are there too. This page can only end sharing, so a stolen sign-in cannot let anyone in.</p>
        """
    }

    private var browserList: String {
        let mine = context.session.browser.id
        let ordered = browsers.filter { $0.id == mine } + browsers.filter { $0.id != mine }
        let lines = ordered.map { browser -> String in
            let signedIn = "Signed in " + context.clock.day(browser.signedInAt)
            let lapses = "Lapses \(context.clock.day(browser.lapsesAt))" + (browser.lapsesByUse ? " if not used again" : "")
            let (title, about) = browser.id == mine
                ? ("This browser", "\(browser.label), as reported. \(signedIn). \(lapses)")
                : (browser.label, "As reported. \(signedIn), last used \(context.clock.text(browser.lastUsedAt)). \(lapses)")
            return "<li class=\"row\"><div>\(OwnerPages.escape(title))\(Context.small(about))</div></li>"
        }
        return """
            <h2>Browsers signed in as you</h2><ul class="rows">\(lines.joined())</ul>\
            <p class="hint">A sign-in lapses after \(TimingConstants.sharingSignInUnusedSeconds / 86_400) days without use, or \
            \(TimingConstants.sharingSignInMaxSeconds / 86_400) days in all. Then that browser needs a new code from your Mac.</p>\
            <p class="hint">To sign out another browser, open mirroir in your Mac&rsquo;s menu bar and choose Manage sharing. Do \
            not sign in on the iPhone you share: people who watch it would see this page.</p>
            """
    }
}
