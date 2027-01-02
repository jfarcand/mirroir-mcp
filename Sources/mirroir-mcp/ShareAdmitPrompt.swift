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
// ABOUTME: The `share admit` loop: who waits for the share, the mark to check, the code to read out, and how it ended.
// ABOUTME: Pure but for its closures, like ApprovalPrompt. The code works only while this runs, and is typed by the guest.

import Foundation
import HelperLib

enum ShareAdmitPrompt {

    enum Event: Equatable, Sendable {
        /// A line typed, without its line break.
        case line(String)
        case reply(ShareReply)
        /// Serve closed the channel, or sent a line that is not a reply.
        case channelClosed
        case inputClosed
    }

    struct Terminal {
        let next: () -> Event
        let show: (String) -> Void
        /// Forget what was typed and not yet read, so that nothing typed before a code was shown answers it.
        let discardTyped: () -> Void
        /// The share as it is now; nil once it is over.
        let look: () -> SharedWith?
        /// Refuse the request with this id, which cancels the link.
        let refuse: (UUID) -> Void
    }

    /// Wait for `share`'s guest and show the code, until they are in or cannot be.
    ///
    /// - Returns: 0 when the guest was let in or refused, else 1.
    static func run(_ share: SharedWith, _ terminal: Terminal, clock: (Date) -> SharingText.Clock = { .init(now: $0) }) -> Int32 {
        let name = share.name
        if case .endNotSaved = share.state { return over(name, terminal) }
        if share.waiting == nil, share.link == .none {
            terminal.show(share.admittedAt == nil ? needsLink(name) : alreadyIn(name))
            return 1
        }
        var shown: ShownGuestCode?
        while true {
            switch terminal.next() {
            case .line(let typed):
                let answer = typed.trimmingCharacters(in: .whitespaces)
                guard let shown, !answer.isEmpty else { continue }
                guard answer.lowercased() == ApprovalPrompt.refusal else {
                    terminal.show("\(name) types the code on their page; nothing is typed here. \(question)")
                    continue
                }
                terminal.refuse(shown.waiting.id)
            case .reply(.admission(let code?)):
                if let shown, shown.waiting.id == code.waiting.id {
                    if code.wrongCodes > shown.wrongCodes {
                        terminal.show("\(SharingText.count(code.wrongCodes, "wrong code", "wrong codes")) so far. "
                            + "Ask for the mark again, then read the code again.")
                    }
                } else {
                    terminal.discardTyped()
                    terminal.show(admission(code, name: name, until: clock(Date()).text(share.endsAt)))
                }
                shown = code
            case .reply(.admission(nil)):
                guard let now = terminal.look() else { return over(name, terminal) }
                if let at = now.admittedAt, at != share.admittedAt {
                    terminal.show("\(name) is in\(now.browser.map { ": \(printable($0)), as reported" } ?? "").")
                    return 0
                }
                if let end = ending(now) {
                    terminal.show(end.text)
                    return end.code
                }
                terminal.show(shown == nil ? waiting(name)
                    : "\nNobody typed the code in time, and it stopped working. Ask \(name) to press Continue again.")
                shown = nil
            case .reply(.gone):
                return over(name, terminal)
            case .reply(.refused(let text)):
                terminal.show(text)
                return 1
            case .reply(.busy):
                terminal.show("Too many windows and commands use sharing on this Mac. Close some, then try again.")
                return 1
            case .reply: continue
            case .channelClosed:
                terminal.show("serve stopped answering. Nobody was let in.")
                return 1
            case .inputClosed:
                terminal.show("The terminal's input ended. Nobody was let in.")
                return 1
            }
        }
    }

    private static func over(_ name: String, _ terminal: Terminal) -> Int32 {
        terminal.show("\(name)'s share has ended.")
        return 1
    }

    // MARK: - Words

    static let question = "Type \(ApprovalPrompt.refusal) here to refuse and cancel this link."

    static func waiting(_ name: String) -> String {
        """
        Waiting for \(name) to open the link and press Continue.
        Keep this running: the code works only meanwhile. Ctrl-C stops it and refuses nobody.
        """
    }

    static func admission(_ code: ShownGuestCode, name: String, until: String) -> String {
        """

        Someone opened \(name)'s link. Call \(name) to check that it is them.

          Guest        \(name)
          Until        \(until)
          Browser      \(printable(code.waiting.browser)), as reported
          Address      \(printable(code.waiting.address)), as reported by the relay

          1. Ask \(name) which mark their page shows. It must be    \(code.mark)
          2. Then read them this code                             \(code.code)

        Another mark means somebody else has the link: read them nothing. \(question)
        Read this code only to \(name), on a call. Never read out an app's code.
        """
    }

    private static func ending(_ share: SharedWith) -> (text: String, code: Int32)? {
        let again = "\(share.name)'s share stays. Call \(share.name), then run `mirroir-mcp share link \(quoted(share.name))`."
        switch share.trouble {
        case .twoBrowsers(let browsers):
            let rows = browsers.map { "  \(printable($0.browser)), \(printable($0.address))" }.joined(separator: "\n")
            return ("\nTwo browsers opened this link. Somebody else may have it.\n\n\(rows)\n\nBrowser and address as reported. "
                + "Neither was let in, and the link is cancelled.\n\(again)", 1)
        case .tooManyWrongCodes: return ("\nToo many wrong codes. The link is cancelled.\n\(again)", 1)
        case .refused: return ("Refused, and the link is cancelled.\n\(again)", 0)
        case nil: return share.link == .none ? (needsLink(share.name), 1) : nil
        }
    }

    private static func needsLink(_ name: String) -> String {
        "\(name) needs a new link: run `mirroir-mcp share link \(quoted(name))`."
    }

    private static func alreadyIn(_ name: String) -> String {
        "\(name) is already let in. For another browser, run `mirroir-mcp share link \(quoted(name))`: "
            + "it replaces the one \(name) uses now."
    }

    /// `name` as a shell takes it in one word.
    static func quoted(_ name: String) -> String {
        let plain = name.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0) }
        return plain && !name.hasPrefix("-") ? name : "'" + name.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func printable(_ text: String) -> String {
        TerminalText.clean(text, max: TimingConstants.oauthApprovalMaxFieldCharacters)
    }
}
