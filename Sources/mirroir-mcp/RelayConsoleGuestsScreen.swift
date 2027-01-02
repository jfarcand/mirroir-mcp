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
// ABOUTME: The words of the terminal app's guests screens: who watches, one person, letting somebody in, sharing, stopping.
// ABOUTME: Pure. What a browser says of itself and its address are always "as reported"; a code is only on its own screen.

import Foundation
import HelperLib

enum RelayConsoleGuestsScreen {

    typealias Guests = RelayConsoleSnapshot.Guests
    typealias Line = RelayConsoleSnapshot.GuestLine
    typealias Key = RelayConsoleSnapshot.GuestKey

    /// The time a share lasts unless another is typed.
    static let defaultTime = "\(TimingConstants.sharingDefaultLifetimeSeconds / 3_600)h"
    private static let longestTime = SharingText.span(TimingConstants.sharingMaxLifetimeSeconds)

    static let withoutServe = Line.notice(.fail, ShareOwnerService.needsServe)
    static let busy = "Too many windows and commands use sharing on this Mac. Close some, then try again."
    /// How many browsers asking to sign in are shown at once: what fits the smallest window.
    static let signInsShown = 2
    private static let back = Key("esc", "back")
    private static let quit = Key("q", "quit")

    /// The seconds `typed` stands for.
    ///
    /// - Throws: what to type instead.
    static func seconds(_ typed: String) throws -> Int {
        guard let seconds = try? ShareCommand.time(typed.trimmingCharacters(in: .whitespaces)) else {
            throw ShareCommand.Failure.refused("Type a number and m, h or d, such as 2h or 3d, at most \(longestTime).")
        }
        return seconds
    }

    static func printable(_ text: String) -> String {
        TerminalText.clean(text, max: TimingConstants.oauthApprovalMaxFieldCharacters)
    }

    /// "14:05", or the day and the time of another day.
    private static func brief(_ text: String) -> String { text.replacingOccurrences(of: "today, ", with: "") }

    // MARK: - The panel

    static let unreadable = RelayConsoleSnapshot.Row(status: .fail, detail: "the list of shares cannot be read: press g")

    static func panelRow(_ view: SharingView) -> RelayConsoleSnapshot.Row? {
        let list = view.list
        let ask = ": press g"
        if list.isUnreadable { return unreadable }
        if list.shares.contains(where: \.isOver) { return .init(status: .fail, detail: "an end is not saved\(ask)") }
        let watching = list.shares.contains(where: \.isWatching) ? " " + SharingText.watching(list) : ""
        // What waits for the owner comes first: a narrow window cuts the end.
        if let waiting = waiting(list) { return .init(status: .wait, detail: waiting + ask + (watching.isEmpty ? "" : "." + watching)) }
        if !view.signIns.isEmpty { return .init(status: .wait, detail: "A browser asks to sign in as you\(ask)" + (watching.isEmpty ? "" : "." + watching)) }
        guard !list.shares.isEmpty else { return nil }
        guard watching.isEmpty else { return .init(status: .ok, detail: SharingText.watching(list)) }
        return .init(status: .info, detail: "shared with \(SharingText.count(list.shares.count, "person", "people")), nobody is watching")
    }

    /// "Priya is waiting", without a full stop.
    private static func waiting(_ list: SharingList) -> String? {
        let names = list.shares.filter { $0.waiting != nil }.map(\.name)
        guard let last = names.last else { return nil }
        return names.count == 1 ? "\(last) is waiting" : "\(names.dropLast().joined(separator: ", ")) and \(last) are waiting"
    }

    // MARK: - The list

    /// The screen while `reply` holds no list.
    static func noList(_ reply: ShareReply?) -> Guests {
        let line: Line
        switch reply {
        case .busy: line = .notice(.fail, busy)
        case .refused(let why): line = .notice(.fail, why)
        default: line = .text("Asking mirroir who the iPhone is shared with.")
        }
        return Guests(lines: [.heading("Guests"), line], keys: [back, quit])
    }

    static func list(_ view: SharingView, selected: ShareID?, _ clock: SharingText.Clock) -> Guests {
        let list = view.list
        var lines: [Line] = [.heading("Guests")]
        var keys: [Key] = []
        if list.isUnreadable {
            lines.append(.notice(.fail, "The list of shares could not be read, so nobody can watch. Press s to remove it, then share again."))
        } else {
            let unsaved = list.shares.count(where: \.isOver)
            lines.append(.text((list.shares.isEmpty ? "The iPhone is shared with nobody." : SharingText.watching(list))
                + (unsaved == 0 ? "" : unsaved == 1 ? " One end is not saved." : " \(unsaved) ends are not saved.")
                + (waiting(list).map { " \($0): select them and press enter." } ?? "")))
        }
        if !view.signIns.isEmpty {
            lines.append(.notice(.wait, "A browser asks to sign in as you. Press b to see its code."))
        }
        if view.page == nil { lines.append(withoutServe) }
        if !list.shares.isEmpty { lines.append(.blank) }
        for share in list.shares { lines += rows(share, isSelected: share.id == selected, clock) }
        if list.shares.contains(where: \.isOver) {
            lines += [.blank, .text("Make sure ~/.mirroir-mcp/sharing can be written, then press x.")]
        } else if !list.shares.isEmpty {
            lines += [.blank, .muted(SharingText.whatTheySee)]
        }
        let chosen = list.shares.first { $0.id == selected }
        if list.shares.count > 1 || (chosen == nil && !list.shares.isEmpty) { keys.append(Key("updown", "select")) }
        if chosen != nil { keys.append(Key("enter", "open")) }
        if !view.signIns.isEmpty { keys.append(Key("b", "sign-in code", short: "code")) }
        if view.page != nil { keys.append(Key("n", "share")) }
        if let chosen { keys.append(Key("x", chosen.isOver ? "end again" : "end")) }
        if !list.shares.isEmpty || list.isUnreadable { keys.append(Key("s", "stop all", short: "stop")) }
        return Guests(lines: lines, keys: keys + [back, quit])
    }

    private static func rows(_ share: SharedWith, isSelected: Bool, _ clock: SharingText.Clock) -> [Line] {
        let (status, state) = now(share)
        var row = Line(kind: .row, status: status, selected: isSelected, name: share.name, state: state)
        row.since = since(share, clock)
        row.until = share.isOver ? "" : "until " + brief(clock.text(share.endsAt))
        return [row] + SharingText.warnings(share, clock).map { .note(brief($0)) }
    }

    private static func now(_ share: SharedWith) -> (RelayConsoleSnapshot.Status, String) {
        switch share.state {
        case .endNotSaved: return (.fail, "ended, not saved")
        case .watching: return (.ok, "watching now")
        case .notWatching:
            if share.waiting != nil { return (.wait, "waiting for you") }
            return share.needsNewLink ? (.wait, "needs a new link") : (.info, "not watching")
        }
    }

    private static func since(_ share: SharedWith, _ clock: SharingText.Clock) -> String {
        switch share.state {
        case .endNotSaved(let at): return brief(clock.text(at, seconds: true))
        case .notWatching(let lastSeen?) where share.waiting == nil:
            // A day is enough for another day: with its time it would be cut.
            let text = clock.text(lastSeen)
            return "last seen " + (text.hasPrefix("today, ") ? brief(text) : clock.day(lastSeen))
        default: return brief(SharingText.since(share, clock) ?? "")
        }
    }

    // MARK: - One person

    static func person(_ share: SharedWith, _ clock: SharingText.Clock) -> Guests {
        let (status, state) = now(share)
        let (name, figures) = (share.name, share.figures)
        var lines: [Line] = [.field("Guest", name), .field("Now", state + ", " + brief(SharingText.since(share, clock) ?? ""), status),
                             .field("Until", clock.text(share.endsAt))]
        if share.isOver {
            lines[1] = .field("Now", "ended, not saved, " + since(share, clock), status)
            return Guests(lines: lines + [.blank, .text("After a restart, \(name) could come back. Make sure ~/.mirroir-mcp/sharing can be "
                + "written, then press x.")], keys: [Key("x", "end again"), back])
        }
        if figures.visits > 0 {
            lines.append(.field("Page open for", SharingText.span(figures.seconds) + ", " + SharingText.count(figures.visits, "visit", "visits")))
        }
        lines.append(.field("Browser", share.browser.map { printable($0) + ", as reported" } ?? "nobody was let in yet"))
        if let address = figures.address { lines.append(.field("Address", reported(address))) }
        if figures.refused > 0 {
            lines.append(.field("Refused", SharingText.refusals(figures) + (figures.lastRefusedAt.map { (figures.refused == 1 ? ", " : ", last ") + clock.text($0) } ?? "")))
        }
        lines.append(.field("Made", clock.text(share.createdAt)))
        lines.append(.blank)
        lines += SharingText.warnings(share, clock).prefix(share.trouble == nil ? 0 : 1).map { .notice(.wait, $0) }
        lines.append(.muted(aboutLink(share, clock)))
        let letIn = share.waiting == nil ? [] : [Key("enter", "let them in", short: "let in")]
        return Guests(lines: lines, keys: letIn + [Key("e", "more time"), Key("l", "new link"), Key("x", "end"), back])
    }

    private static func aboutLink(_ share: SharedWith, _ clock: SharingText.Clock) -> String {
        let name = share.name
        if share.waiting != nil { return "\(name) opened the link and waits for you: press enter." }
        if case .usable(let until) = share.link { return "\(name) has a link to use before \(clock.text(until)). A new link replaces it." }
        return share.admittedAt == nil ? "\(name) needs a new link: press l."
            : "A new link disconnects the browser \(name) uses now, once it is used."
    }

    private static func reported(_ address: String) -> String { printable(address) + ", as reported" }

    // MARK: - Letting somebody in

    static func admit(_ share: SharedWith, _ code: ShownGuestCode?, isOver: Bool, _ clock: SharingText.Clock) -> Guests {
        let name = share.name
        let who: [Line] = [.field("Guest", name), .field("Until", clock.text(share.endsAt))]
        let newLink = Key("l", "new link")
        if let code {
            var lines = who + [
                .field("Browser", printable(code.waiting.browser) + ", as reported"), .field("Address", reported(code.waiting.address)), .blank,
                .step("1. Ask \(name) which mark their page shows. It must be", code.mark), .step("2. Then read them this code", code.code), .blank]
            if code.wrongCodes > 0 {
                lines.append(.notice(.wait, SharingText.count(code.wrongCodes, "wrong code", "wrong codes")
                    + " so far. Ask for the mark again."))
            }
            lines += [.text("Another mark means somebody else has the link: press x. \(name)'s share stays. Then press l for a new link."),
                      .blank, .text("Read this code only to \(name), on a call. Never read out an app's code.")]
            return Guests(lines: lines, keys: [Key("x", "refuse and cancel this link", short: "refuse"), newLink, back])
        }
        let stays = "\(name)'s share stays. Call \(name), then press l for a new link."
        var lines = who + [.blank]
        switch share.trouble {
        case .twoBrowsers(let browsers):
            lines += [.notice(.fail, "Two browsers opened this link. Somebody else may have it."), .blank]
            lines += browsers.map { .text("\(brief(clock.text($0.since)))  \(printable($0.browser)), \(printable($0.address))") }
            lines += [.muted("Browser and address as reported."), .blank, .text("Neither was let in, and the link is cancelled. " + stays)]
        case .tooManyWrongCodes: lines += [.notice(.fail, "Too many wrong codes. The link is cancelled."), .blank, .text(stays)]
        case .refused: lines += [.notice(.info, "Refused, and the link is cancelled."), .blank, .text(stays)]
        case nil where isOver: lines.append(.notice(.fail, "mirroir stopped answering, so no code is shown. Press esc, then try again."))
        case nil where share.link == .none: lines.append(.text("The link lets nobody in any more. " + stays))
        case nil:
            lines += [.text("Waiting for \(name) to open the link and press Continue."),
                      .muted("Keep this screen open: a code works only while it is shown here.")]
        }
        return Guests(lines: lines, keys: [newLink, back])
    }

    /// The guest was let in.
    static func isIn(_ share: SharedWith) -> String {
        "\(share.name) is in\(share.browser.map { ": \(printable($0)), as reported" } ?? "")."
    }

    // MARK: - Signing a browser in as the owner

    /// - Parameter more: How many others ask, beyond the ones shown.
    static func signIns(_ shown: [ShownSignIn], more: Int, isOver: Bool) -> Guests {
        var lines: [Line] = [.heading("Sign a browser in as you")]
        guard !shown.isEmpty else {
            lines.append(.text(isOver ? "mirroir stopped answering, so no code is shown. Press esc, then try again."
                : "No browser asks to sign in now."))
            return Guests(lines: lines, keys: [back])
        }
        lines += [.text("It will see who watches, and can end sharing. Only if that is you, just now. Another address, or not you? Press x."),
                  .text("Never give this code to anyone, a guest included.")]
        for one in shown {
            lines += [.blank, .field("Browser", printable(one.waiting.browser)), .field("Address", printable(one.waiting.address)),
                      .step("Type this code on that page", one.code)]
        }
        // Said once, so that a long address leaves the codes in sight in the smallest window.
        lines += [.blank, .muted("Browser and address as reported.")]
        if more > 0 { lines.append(.muted("\(more) more \(more == 1 ? "asks" : "ask"). Refuse these to see \(more == 1 ? "it" : "them").")) }
        return Guests(lines: lines, keys: [Key("x", shown.count == 1 ? "refuse" : "refuse these", short: "refuse"), back])
    }

    // MARK: - Sharing

    static func form(_ form: ShareForm, _ clock: SharingText.Clock) -> Guests {
        let typed = form.name.text.trimmingCharacters(in: .whitespaces)
        let name = typed.isEmpty ? "They" : typed
        return Guests(lines: [
            .heading("Share this iPhone"), field("Who", form.name, isOn: !form.isOnTime), field("For", form.time, isOn: form.isOnTime),
            .muted(until(form.time, clock)), .blank,
            .text("\(name) will see everything on the screen, messages and codes included."),
            .text("\(name) cannot tap or type, and copied text is not sent."), .blank,
            .text("While \(typed.isEmpty ? "they are" : typed + " is") connected, it counts toward your plan's usage."),
            .text("Consider turning on a Focus on the iPhone first."),
        ], keys: [Key("updown", "who or time"), Key("enter", "make the link", short: "make"), Key("esc", "cancel")])
    }

    static func moreTime(_ name: String, _ typed: TypedText, _ clock: SharingText.Clock) -> Guests {
        Guests(lines: [.heading("More time for \(name)"), field("For", typed, isOn: true), .muted(until(typed, clock)), .blank,
                       .text("Counted from now. \(name) needs no new link and no new code.")],
               keys: [Key("enter", "give more time", short: "give"), Key("esc", "cancel")])
    }

    private static func field(_ label: String, _ typed: TypedText, isOn: Bool) -> Line {
        .field(label, isOn ? typed.text + "_" : typed.text, selected: isOn)
    }

    private static func until(_ typed: TypedText, _ clock: SharingText.Clock) -> String {
        guard let seconds = try? seconds(typed.text) else {
            return "Type a number and m, h or d, such as 2h or 3d. \(longestTime) at most."
        }
        return "Until \(clock.text(clock.now.addingTimeInterval(TimeInterval(seconds)))). \(longestTime) at most."
    }

    static func link(_ link: MadeLink, _ clock: SharingText.Clock) -> Guests {
        let name = link.name
        var lines: [Line] = [
            .heading("\(name)'s private link"), .text("\(name) can watch until \(clock.text(link.endsAt)). This link is shown this once."), .blank,
            .value(link.url), .blank, .text("Send it to \(name), then call them and press enter."),
            .text("The link alone lets nobody in. It works for one browser, and \(name) must use it before \(clock.text(link.usableUntil))."),
        ]
        if link.replacesBrowser { lines.append(.text("Once it is used, the browser \(name) uses now is disconnected.")) }
        return Guests(lines: lines + [.blank, .muted(SharingText.whatTheySee)],
                      keys: [Key("c", "copy the link", short: "copy"), Key("enter", "let them in", short: "let in"), Key("esc", "done")],
                      link: link.url)
    }

    // MARK: - Stopping

    static func stopAll(_ list: SharingList) -> Guests {
        let watching = list.shares.filter(\.isWatching).map(\.name)
        let cut = watching.isEmpty ? "" : " and disconnects \(watching.joined(separator: ", "))"
        let what = list.isUnreadable ? "This removes the list of shares that cannot be read, and ends every share."
            : "This ends \(SharingText.count(list.shares.count, "share", "shares"))\(cut)."
        return Guests(lines: [.heading("Stop all sharing"), .text(what + " Each person will need a new link.")],
                      keys: [Key("y", "stop all sharing", short: "stop all"), Key("esc", "cancel")])
    }
}
