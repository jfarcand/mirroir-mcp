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
// ABOUTME: The words of mirroir.app's sharing: its menu rows, its notices and the lines of what happened.
// ABOUTME: Names are the owner's own; what a browser says of itself, and its address, are always "as reported".

import Foundation
import HelperLib

enum MenuBarSharingText {

    typealias Clock = SharingText.Clock

    /// The names said in one sentence; the others are counted.
    static let mostNames = 4

    static let sharedWith = "Shared with"
    static let share = "Share this iPhone…"
    static let shareWindow = "Share this iPhone"
    static let manage = "Manage sharing…"
    static let manageWindow = "Sharing"
    static let stopAll = "Stop all sharing…"
    static let details = "Details…"
    static let moreTime = "More time…"
    static let newLink = "New link…"
    static let checkAndLetIn = "Check and let in…"
    static let endAgain = "End again"
    static let showFolder = "Show the folder"
    static let seeWho = "See who…"
    static let signInWindow = "Sign a browser in as you"

    static func allGuests(_ count: Int) -> String { "All \(count) guests…" }
    static func end(_ name: String) -> String { "End \(name)'s share" }
    static func letInWindow(_ name: String) -> String { "Let \(name) in" }
    static func newLinkWindow(_ name: String) -> String { "New link for \(name)" }
    static func moreTimeWindow(_ name: String) -> String { "More time for \(name)" }

    static func printable(_ text: String) -> String {
        TerminalText.clean(text, max: TimingConstants.oauthApprovalMaxFieldCharacters)
    }
    static func asReported(_ text: String) -> String { printable(text) + ", as reported" }

    /// "Today, 14:12", to begin a cell or a sentence.
    static func begins(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    // MARK: - A share

    /// The line under a name in the menu.
    static func row(_ share: SharedWith, _ clock: Clock) -> String {
        switch share.state {
        case .endNotSaved(let at): return "Ended " + clock.text(at) + ", not saved"
        case .watching: return "Watching now. Ends " + clock.text(share.endsAt)
        case .notWatching:
            if share.waiting != nil { return "Link opened, waiting for you" }
            if share.needsNewLink { return "Needs a new link. Ends " + clock.text(share.endsAt) }
            if share.admittedAt == nil, case .usable(let end) = share.link { return "Not let in yet. The link works until " + clock.text(end) }
            return "Not watching now. Can watch until " + clock.text(share.endsAt)
        }
    }

    /// "Watching since 13:50".
    static func now(_ share: SharedWith, _ clock: Clock) -> String {
        let since = SharingText.since(share, clock)
        if share.isWatching { return "Watching " + (since ?? "now") }
        return SharingText.state(share) + (since.map { ", " + $0 } ?? "")
    }

    // MARK: - Notices

    static func comesBackTitle(_ name: String) -> String { "\(name)'s share could come back" }
    static func comeBackTitle(_ count: Int) -> String { "\(count) shares could come back" }
    static func comeBackText(_ names: [String]) -> String {
        "\(SharingText.names(names, most: mostNames)) are disconnected, but this Mac could not save it. Do not restart the Mac "
            + "or turn the relay off and on. Check that the disk is not full, then end them again."
    }
    static func comesBackText(_ name: String) -> String {
        "\(name) is disconnected, but this Mac could not save it. Do not restart the Mac or turn the relay off and on. "
            + "Check that the disk is not full, then end it again."
    }

    static let everyoneTitle = "Everyone's share ended"
    static func everyoneText(_ name: String?, wasUnreadable: Bool) -> String {
        if wasUnreadable {
            return "This Mac could not read its list of shares, so it removed it. Share again: each person needs a new link."
        }
        return "This Mac could not save the end\(name.map { " of \($0)'s share" } ?? ""), so it ended every share. "
            + "Check that the disk is not full, then share again: each person needs a new link."
    }

    static func closingTitle(_ name: String?) -> String { name.map { "\($0)'s share has ended" } ?? "Every share has ended" }
    static let closingText = "The last connection is still closing. Look at the Sharing window in a moment to see that it is gone."

    static let busyTitle = "Sharing is busy"
    static let unreadableTitle = "This Mac cannot read its list of shares"
    static let unreadableText = "Nobody can watch. Stop all sharing to remove the list, then share again."

    static func openedTitle(_ name: String) -> String { "Someone opened \(name)'s link" }
    static func openedText(_ name: String, browser: String) -> String {
        "\(asReported(browser)). Call \(name) to check that it is them."
    }

    static func signInTitle(_ count: Int) -> String {
        count == 1 ? "A browser asks to sign in as you" : "\(count) browsers ask to sign in as you"
    }
    static func signInText(browser: String) -> String {
        "\(asReported(browser)). If you did not just press Sign in on your sharing page, refuse it."
    }

    /// The notification's second line: macOS keeps it, so it says nothing of the request.
    static let openTheMenu = "Open the mirroir menu to check who it is."

    static let alreadyOver = "That is already over."

    /// In place of an app's code while a guest's is on screen.
    static let codeHidden = "Its code shows here once you close the window that lets a guest in. "
        + "You read a guest's code out on a call, and an app's code must never be read to anyone."

    // MARK: - Before something is done

    static let notReachable = "Guests cannot reach this Mac yet. If the relay was just turned on, wait a moment, then try again."
    static let agentTooOld = "The background agent is older than this app. Update it from the mirroir menu first."

    static let notPaired = "The relay no longer lets guests through to this Mac. Pair this Mac again from the mirroir menu first."
    static let alarmOpen = "Somebody else got a certificate for this Mac's address. Answer that in the mirroir menu first."

    static let stopQuestion = "Stop sharing with everyone?"
    static let stopButton = "Stop all sharing"
    static func stopText(_ list: SharingList?) -> String {
        let names = list?.shares.filter { !$0.isOver }.map(\.name) ?? []
        let who = names.isEmpty ? "Every share ends." : "\(SharingText.names(names, most: mostNames)) can no longer watch."
        return who + " To share with one of them again, you send a new link. Your own apps keep their access."
    }

    static func restartQuestion(_ names: [String]) -> String { "\(SharingText.names(names, most: mostNames)) could come back. Go on?" }
    static let restartText = "This restarts mirroir's agent, and it has an end that this Mac could not save. "
        + "After the restart, they could watch again. End it again first."
    static let restartButton = "Restart all the same"

    // MARK: - What happened

    /// The lines of a share's activity, newest first.
    static func events(_ events: [ShareEvent], connectedSince: Date?, _ clock: Clock) -> [(when: String, what: String)] {
        var lines: [(when: String, what: String)] = []
        if let since = connectedSince {
            let open = Int(clock.now.timeIntervalSince(since))
            lines.append((begins(clock.text(since)), "Page opened, \(SharingText.span(open)) so far"))
        }
        // Of two in one moment, the one written last is the newest.
        let newestFirst = events.enumerated().sorted { ($0.element.at, $0.offset) > ($1.element.at, $1.offset) }
        return lines + newestFirst.map { (begins(clock.text(start(of: $0.element))), what($0.element, clock)) }
    }

    private static func start(of event: ShareEvent) -> Date {
        if case .visit(let visit) = event.kind { return visit.start }
        return event.at
    }

    private static func what(_ event: ShareEvent, _ clock: Clock) -> String {
        switch event.kind {
        case .made(let until): return "You shared the iPhone, until \(clock.text(until))"
        case .linkMade: return "You made a new link"
        case .linkOpened: return "The link was opened"
        case .wrongCode: return "1 wrong code"
        case .twoBrowsers: return "Two browsers opened the link. Neither was let in."
        case .refused: return "You refused the browser that asked"
        case .admitted(let browser): return "You let in \(asReported(browser))"
        case .takenOver(let same): return "Another connection took over, from \(same ? "the same" : "another") address"
        case .visit(let visit): return "Page open, \(SharingText.span(Int(visit.seconds)))"
        case .moreTime(let until): return "You gave more time, until \(clock.text(until))"
        case .ended(let ending): return how(ending)
        }
    }

    /// How a share ended.
    static func how(_ ending: ShareEnding) -> String {
        switch ending.cause {
        case .mac: return "You ended it on this Mac"
        case .page: return "You ended it on your sharing page"
        case .time: return "It reached its end time"
        case .listRemoved: return "It ended with the list of shares"
        case .unknown: return "It ended, and why is not recorded"
        }
    }
}
