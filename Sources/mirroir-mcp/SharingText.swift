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
// ABOUTME: The words for a share, the same in the commands, the terminal app, the menu and the owner's page.
// ABOUTME: Pure: this Mac's own values and the names the owner chose; what a browser says of itself is always "as reported".

import Foundation
import HelperLib

enum SharingText {

    private static let minute = 60
    private static let hour = 3_600
    private static let day = 24 * 3_600

    static let busy = "Too many windows and commands use sharing on this Mac. Close some, then try again."
    static let whatTheySee = "They can only watch, and they see everything on the screen, messages and codes included."

    /// Where the times are read: this Mac's calendar and zone.
    struct Clock {
        let now: Date
        var timeZone: TimeZone = .current

        /// "today, 22:20", "tomorrow, 18:00" or "Dec 29, 17:20".
        func text(_ date: Date, seconds: Bool = false) -> String {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let time = format(date, seconds ? "HH:mm:ss" : "HH:mm")
            if calendar.isDate(date, inSameDayAs: now) { return "today, " + time }
            if let next = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: next) {
                return "tomorrow, " + time
            }
            return format(date, "MMM d") + ", " + time
        }

        /// "Dec 28".
        func day(_ date: Date) -> String { format(date, "MMM d") }

        private func format(_ date: Date, _ pattern: String) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = pattern
            return formatter.string(from: date)
        }
    }

    /// `seconds` in its two largest units: "1 day 3 h", "3 h 18 min", "42 min".
    static func span(_ seconds: Int) -> String {
        let (days, hours, minutes) = (seconds / day, seconds % day / hour, seconds % hour / minute)
        if days > 0 { return count(days, "day", "days") + (hours > 0 ? " \(hours) h" : "") }
        if hours > 0 { return "\(hours) h" + (minutes > 0 ? " \(minutes) min" : "") }
        return minutes > 0 ? "\(minutes) min" : "less than a minute"
    }

    static func count(_ number: Int, _ one: String, _ many: String) -> String {
        "\(number) \(number == 1 ? one : many)"
    }

    // MARK: - A share

    /// "Watching now", "Waiting for you", "Not watching now", "Not let in yet", "Needs a new link" or "Ended, not saved".
    static func state(_ share: SharedWith) -> String {
        switch share.state {
        case .endNotSaved: return "Ended, not saved"
        case .watching: return "Watching now"
        case .notWatching:
            if share.waiting != nil { return "Waiting for you" }
            if share.needsNewLink { return "Needs a new link" }
            return share.admittedAt == nil ? "Not let in yet" : "Not watching now"
        }
    }

    /// Since when it is in that state, or when it was last in another; nil when there is nothing to say.
    static func since(_ share: SharedWith, _ clock: Clock) -> String? {
        switch share.state {
        case .endNotSaved(let at): return "ended " + clock.text(at, seconds: true)
        case .watching(let since): return "since " + clock.text(since)
        case .notWatching(let lastSeen):
            if let waiting = share.waiting { return "opened the link " + clock.text(waiting.since) }
            if let lastSeen { return "last seen " + clock.text(lastSeen) }
            guard share.admittedAt == nil else { return "never watched" }
            if case .usable(let end) = share.link { return "the link works until " + clock.text(end) }
            return "never let in"
        }
    }

    /// What the owner should know of it: what went wrong with its link, and what happened in the last day.
    static func warnings(_ share: SharedWith, _ clock: Clock) -> [String] {
        if case .endNotSaved = share.state { return ["after a restart, \(share.name) could come back"] }
        var lines: [String] = []
        switch share.trouble {
        case .twoBrowsers: lines.append("two browsers opened the link; neither was let in")
        case .tooManyWrongCodes: lines.append("too many wrong codes; the link is cancelled")
        case .refused: lines.append("you refused the browser that asked; the link is cancelled")
        case nil: break
        }
        let recent = { (date: Date?) in date.flatMap { clock.now.timeIntervalSince($0) < TimeInterval(day) ? $0 : nil } }
        if let last = recent(share.figures.lastRefusedAt) {
            lines.append(refusals(share.figures) + (share.figures.refused == 1 ? ", " : ", last ") + clock.text(last))
        }
        if let taken = recent(share.figures.takenOverAt) { lines.append("another connection took over, " + clock.text(taken)) }
        return lines
    }

    /// "2 wrong codes", or "3 refused attempts" when some were not wrong codes.
    static func refusals(_ figures: ShareFigures) -> String {
        figures.wrongCodes == figures.refused ? count(figures.refused, "wrong code", "wrong codes")
            : count(figures.refused, "refused attempt", "refused attempts")
    }

    /// Who is watching, as a sentence.
    static func watching(_ list: SharingList) -> String {
        let watching = list.shares.filter(\.isWatching).map(\.name)
        guard !watching.isEmpty else { return "Nobody is watching." }
        return names(watching) + (watching.count == 1 ? " is watching." : " are watching.")
    }

    /// "Robin", "Robin and Priya", "Robin, Priya and Alex", or the first `most` "and 12 others".
    static func names(_ names: [String], most: Int = .max) -> String {
        if names.count > most {
            return names.prefix(most).joined(separator: ", ") + " and " + count(names.count - most, "other", "others")
        }
        guard let last = names.last, names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }

    // MARK: - An end

    /// What an End of `name`'s share, or of every share when nil, did.
    static func ended(_ result: ShareEndResult, asked name: String?) -> String {
        let whose = name.map { "\($0)'s share" } ?? "Every share"
        switch result.outcome {
        case .ended where name == nil && result.shares.isEmpty:
            return "The iPhone was shared with nobody."
        case .alreadyEnded: return "\(whose) was already over."
        case .ended:
            let cut = result.shares.filter { result.wereWatching.contains($0.id) }.map(\.name)
            let closing = result.isStillClosing ? " The connection is still closing." : ""
            let who = cut.isEmpty ? "" : " Disconnected: \(cut.joined(separator: ", "))."
            return "\(whose) has ended.\(who)\(closing) The links and browsers are refused."
        case .everyoneEnded where result.wasUnreadable:
            return "Everyone's share ended\(name.map { ", not only \($0)'s" } ?? ""). This Mac could not read its list of shares, "
                + "so it removed it. Share again: each person needs a new link."
        case .everyoneEnded:
            return "Everyone's share ended\(name.map { ", not only \($0)'s" } ?? ""). This Mac could not save the end, so it "
                + "removed the list of shares. Check that the disk is not full, then share again: each person needs a new link."
        case .notSaved:
            return "\(whose) has ended, but that is not saved: after a restart, \(name ?? "they") could come back. "
                + "Make sure ~/.mirroir-mcp/sharing can be written, then run this again."
        }
    }
}
