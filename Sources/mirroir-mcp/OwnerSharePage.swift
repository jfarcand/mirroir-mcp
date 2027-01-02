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
// ABOUTME: One share as its owner reads it: what it allows, who uses it, and everything that happened to it.
// ABOUTME: The log it shows holds no picture, no link and no code.

import Foundation
import HelperLib

enum OwnerSharePage {

    private typealias Context = OwnerPageContext

    /// - Parameters:
    ///   - live: The share while it can still be ended; nil once it is over.
    ///   - isUnreadable: The list of shares cannot be read, so a share that is not over is not in it.
    static func response(_ record: ShareRecord, live: SharedWith?, isUnreadable: Bool,
                         _ context: OwnerPageContext) -> HTTPResponse {
        let isOver = live == nil && (record.ending != nil || !isUnreadable)
        let figures = ShareFigures(record, at: context.clock.now)
        let back = "<a class=\"back\" href=\"\(context.listAddress())\">All shares</a>"
        let body = header(record, live, isOver: isOver, context) + (isUnreadable && !isOver ? OwnerListPage.unreadable : "")
            + totals(record, figures, isOver: isOver, context) + allows
            + user(record, live, figures, context) + activity(record, context) + (live == nil ? "" : more(record.name))
        return OwnerPages.console(title: "\(record.name) - Sharing", back: back, body: body, context)
    }

    private static func header(_ record: ShareRecord, _ live: SharedWith?, isOver: Bool, _ context: OwnerPageContext) -> String {
        let status: String
        if let live {
            let state = OwnerShareRow.State(live, context)
            if case .watching(let since) = live.state {
                status = "<span class=\"status on\">Watching since \(context.brief(since))</span>"
            } else {
                status = state.markup
            }
        } else if isOver {
            let at = record.ending.map { ($0.isAbout ? " about " : " ") + context.brief($0.at) } ?? ""
            status = "<span class=\"status\">Ended\(at)</span>"
        } else {
            status = "<span class=\"status wait\">Cannot be read now</span>"
        }
        let isAgain = if case .endNotSaved? = live?.state { true } else { false }
        let end = live.map {
            context.button(.end($0.id), isAgain ? "End again" : "End this share", style: "danger",
                           what: isAgain ? "Tries again to save the end." : Context.whatEndDoes($0.name))
        } ?? ""
        return "<div class=\"page-head\"><div class=\"title-line\"><h1>\(OwnerPages.escape(record.name))</h1>\(status)"
            + context.asOf(reload: context.address(of: record.id)) + "</div>\(end)</div>"
    }

    private static func totals(_ record: ShareRecord, _ figures: ShareFigures, isOver: Bool,
                               _ context: OwnerPageContext) -> String {
        let until = isOver ? ("Was until", context.cell(record.endsAt)) : ("Until", context.cell(record.endsAt))
        let rows = [until, ("Page open for", figures.visits == 0 ? "Never" : SharingText.span(figures.seconds)),
                    ("Visits", String(figures.visits))]
        let usage = context.mac.relay.map {
            " While someone is connected, it counts toward <a href=\"\(OwnerPages.escape($0.usagePage))\">your plan&rsquo;s "
                + "usage</a>."
        } ?? ""
        return "<dl class=\"totals\">" + rows.map { "<div><dt>\($0.0)</dt><dd>\($0.1)</dd></div>" }.joined() + "</dl>"
            + "<p class=\"hint\">Time their page was open, looked at or not. Short gaps count as one visit.\(usage)</p>"
    }

    private static let allows = "<h2>What this share allows</h2><ul class=\"rows\">" + [
        ("Screen", "Everything on it, messages and codes included", "Can watch"),
        ("Taps and typing", "Refused by this Mac", "No"),
        ("Copied text", "What you copy on the iPhone", "Not sent"),
        ("Connections", "Opening another one closes the first", "One at a time"),
    ].map { "<li class=\"row\"><div>\($0.0)\(Context.small($0.1))</div><span>\($0.2)</span></li>" }.joined() + "</ul>"

    // MARK: - Who

    private static func user(_ record: ShareRecord, _ live: SharedWith?, _ figures: ShareFigures,
                             _ context: OwnerPageContext) -> String {
        var facts: [(String, String)] = []
        if let browser = record.browser, let at = record.admittedAt {
            facts = [("Browser", "\(browser), as reported"),
                     ("Admitted", context.cell(at) + ", with a code from this Mac")]
        } else {
            facts = [("Browser", live?.waiting.map { "\($0.browser), as reported. Not let in yet" } ?? "Nobody was let in yet")]
        }
        if let address = figures.address { facts.append(("Address", address + (context.mac.relay == nil ? "" : ", as reported by the relay"))) }
        facts.append(("Refused attempts", refused(figures, context)))
        return "<h2>Who is using it</h2><dl class=\"facts\">" + facts.map {
            "<dt>\($0.0)</dt><dd>\(OwnerPages.escape($0.1))</dd>"
        }.joined() + "</dl>"
    }

    private static func refused(_ figures: ShareFigures, _ context: OwnerPageContext) -> String {
        guard figures.refused > 0 else { return "None" }
        let count = figures.wrongCodes == figures.refused ? SharingText.count(figures.refused, "wrong code", "wrong codes")
            : String(figures.refused)
        return count + (figures.lastRefusedAt.map { ". Last: " + context.clock.text($0) } ?? "")
    }

    // MARK: - What happened

    private static func activity(_ record: ShareRecord, _ context: OwnerPageContext) -> String {
        var lines: [(String, String?, String)] = []
        if let since = record.visits.connectedSince {
            lines.append(("Connected", SharingText.span(Int(context.clock.now.timeIntervalSince(since))) + " so far",
                          dayAndTime(since, before: "since ", context)))
        }
        // Of two in one moment, the one written last is the newest.
        lines += record.events.enumerated().sorted { ($0.element.at, $0.offset) > ($1.element.at, $1.offset) }
            .map { line($0.element, context) }
        let rows = lines.map { what, detail, when in
            "<tr>" + Context.cell("What", OwnerPages.escape(what) + (detail.map { Context.small($0) } ?? ""))
                + Context.cell("When", OwnerPages.escape(when)) + "</tr>"
        }.joined()
        return """
            <div class="page-head section"><h2>Activity</h2><p class="summary">Newest first, kept \(context.keptDays) days \
            on this Mac</p></div><table class="table activity">\(Context.head([("What", false), ("When", false)]))\
            <tbody>\(rows)</tbody></table><p class="hint">This log holds no picture of the screen, no link and no code. This Mac \
            cannot stop a person from recording what they see.</p>
            """
    }

    private static func line(_ event: ShareEvent, _ context: OwnerPageContext) -> (String, String?, String) {
        let when = context.cell(event.at)
        switch event.kind {
        case .made(let until): return ("Share made on this Mac", "Until " + context.clock.text(until), when)
        case .linkMade: return ("New link made on this Mac", "The one before it stopped working", when)
        case .linkOpened: return ("Link opened", nil, when)
        case .wrongCode: return ("Wrong code refused", nil, when)
        case .twoBrowsers: return ("Two browsers opened the link", "Neither was let in, and the link was cancelled", when)
        case .refused: return ("You refused the browser that asked", "The link was cancelled", when)
        case .admitted(let browser): return ("Browser admitted", browser + ", as reported", when)
        case .takenOver(let same):
            return ("Another connection took over", same ? "From the same address" : "From another address", when)
        case .visit(let visit):
            let end = (visit.isAbout ? "about " : "") + context.time(visit.end, after: visit.start)
            return ("Connected", SharingText.span(Int(visit.seconds)), context.cell(visit.start) + " to " + end)
        case .moreTime(let until): return ("More time given on this Mac", "Until " + context.clock.text(until), when)
        case .ended(let ending):
            return ("Share ended", Context.how(ending.cause), ending.isAbout ? "About " + context.clock.text(event.at) : when)
        }
    }

    /// "Today, since 13:50".
    private static func dayAndTime(_ date: Date, before word: String, _ context: OwnerPageContext) -> String {
        let text = context.cell(date)
        guard let comma = text.range(of: ", ", options: .backwards) else { return text }
        return text[..<comma.upperBound] + word + text[comma.upperBound...]
    }

    private static func more(_ name: String) -> String {
        """
        <h2>More time, or a new link</h2><p class="about">Open mirroir in your Mac&rsquo;s menu bar and choose \
        \(OwnerPages.escape(name)). A share lasts \(OwnerListPage.mostDays) days at most.</p>
        """
    }
}
