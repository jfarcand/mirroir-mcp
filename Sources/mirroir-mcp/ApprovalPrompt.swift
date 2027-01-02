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
// ABOUTME: What `mirroir-mcp auth approve` shows and asks: the waiting requests, each with its code, and no to refuse them.
// ABOUTME: Pure but for its closures. Showing a code is the owner's consent; typing it on the request's page binds it to that browser.

import Foundation
import HelperLib

/// The terminal side of an approval. The loop reads two things: a line the
/// owner typed and a reply from serve. Both arrive as events, so tests script them.
enum ApprovalPrompt {

    /// What the loop waits for.
    enum Event: Equatable, Sendable {
        /// A line typed, without its line break.
        case line(String)
        case reply(ApprovalReply)
        /// Serve closed the channel, or sent a line that is not a reply.
        case channelClosed
        /// The browsers that ask to sign in as the owner, with their codes.
        case signIns([ShownSignIn])
        /// The terminal's input ended.
        case inputClosed
    }

    /// What the loop is given.
    struct Terminal {
        /// Send one request to serve; false when it could not be sent.
        let send: (ApprovalRequest) -> Bool
        /// Wait for the next event.
        let next: () -> Event
        /// Print one line, or several.
        let show: (String) -> Void
        /// Forget what was typed and not yet read, so nothing typed before a
        /// list was shown can answer it.
        let discardTyped: () -> Void
        /// Refuse one browser that asks to sign in as the owner.
        var refuseSignIn: (UUID) -> Void = { _ in }
        /// The browsers signed in as the owner now.
        var signedIn: () -> [SignedInBrowser] = { [] }
    }

    /// The word that refuses every waiting request.
    static let refusal = "no"

    static let secondsPerMinute = 60
    private static let labelWidth = 13

    /// Wait for requests and list them with their codes, until a request's
    /// page sends its code or the owner types `no`. Nothing else typed here
    /// is sent: a code is typed in the browser, never on the Mac.
    ///
    /// - Returns: 0 when a request was approved or the requests were refused, else 1.
    static func run(_ terminal: Terminal) -> Int32 {
        guard terminal.send(.wait) else {
            terminal.show(stopped)
            return 1
        }
        var waitSeconds = 0
        var listed = 0
        var signIns: [ShownSignIn] = []
        let known = Set(terminal.signedIn().map(\.id))
        while true {
            switch terminal.next() {
            case .line(let typed):
                let answer = typed.trimmingCharacters(in: .whitespaces)
                guard listed > 0 || !signIns.isEmpty, !answer.isEmpty else { continue }
                guard answer.lowercased() == refusal else {
                    terminal.show(notHere)
                    continue
                }
                if !signIns.isEmpty {
                    signIns.forEach { terminal.refuseSignIn($0.waiting.id) }
                    terminal.show("Refused \(count(signIns.count, "sign-in", "sign-ins")).")
                    if listed == 0 { return 0 }
                }
                // A `no` that crosses an approval finds the connection that
                // approval already ended: the send fails, and the approval it
                // ended with is still read next. A serve that is gone ends the
                // reading with `channelClosed`.
                _ = terminal.send(.refuseAll)
            case .reply(.waiting(let seconds)):
                waitSeconds = seconds
                terminal.show(waiting(seconds: seconds))
            case .reply(.pending(let requests)):
                if requests.isEmpty {
                    if listed > 0 { terminal.show("\nNo application is waiting any more.") }
                } else {
                    terminal.discardTyped()
                    terminal.show(listing(requests))
                }
                listed = requests.count
            case .signIns(let waiting):
                if waiting.isEmpty {
                    guard !signIns.isEmpty else { continue }
                    signIns = []
                    if let browser = terminal.signedIn().first(where: { !known.contains($0.id) }) {
                        terminal.show(OwnerSignInText.done(browser))
                        return 0
                    }
                    terminal.show("\nNo browser asks to sign in any more.")
                } else {
                    signIns = waiting
                    terminal.discardTyped()
                    terminal.show(OwnerSignInText.listing(waiting))
                }
            case .reply(.approved(let clientName, let nameIsVerified, let returnsTo, let address)):
                terminal.show("Approved: the request returning to \(printable(returnsTo)), "
                    + "\(shownName(clientName, verified: nameIsVerified)), asked from \(printable(address)). "
                    + "Its browser page goes on to the application. \(Self.newAccess)")
                return 0
            case .reply(.refused(let count)):
                terminal.show("Refused \(self.count(count, "request", "requests")).")
                return 0
            case .reply(.timeLimit):
                terminal.show("No request was approved in \(minutes(waitSeconds)). "
                    + "Run the command again when you are ready.")
                return 1
            case .reply(.busy):
                terminal.show("Another mirroir-mcp auth approve, or the mirroir menu bar app, is already waiting on this Mac.")
                return 1
            // The answer to the menu's own connection, never sent to a wait.
            case .reply(.phone): continue
            case .channelClosed:
                terminal.show(stopped)
                return 1
            case .inputClosed:
                terminal.show("The terminal's input ended. Nothing was approved.")
                return 1
            }
        }
    }

    /// Where to see what an application approved here may do, and how to change it.
    static let newAccess = "`mirroir-mcp auth list` shows what it may do; `mirroir-mcp auth access` changes it."

    static let stopped = "serve stopped answering. Nothing was approved."

    static let question = "Type \(refusal) here to refuse every request above."

    /// What a line other than `no` is told.
    static let notHere = "Type the code on the request's page, in the browser that opened it, not here. " + question

    static func waiting(seconds: Int) -> String {
        """
        Waiting for an application to ask. Open its sign-in page now, or use the one already open.
        This stops by itself in \(minutes(seconds)), or with Ctrl-C.
        """
    }

    /// The waiting requests and the question, as the terminal shows them.
    static func listing(_ requests: [ApprovalSummary]) -> String {
        let verb = requests.count == 1 ? "is" : "are"
        var lines = ["", "\(count(requests.count, "application", "applications")) \(verb) waiting for access "
            + "to this Mac's iPhone."]
        for request in requests {
            let returnsTo = request.loopbackOnly
                ? "\(printable(request.redirectHost)), on the computer where that browser runs (not necessarily this Mac)"
                : printable(request.redirectHost)
            lines += [
                "",
                "  Returns to " + returnsTo,
                row("name", shownName(request.clientName, verified: request.nameIsVerified)),
                row("client id", printable(request.clientID)),
                row("access to", "\(printable(request.resource)) (\(printable(request.scope)))"),
                row("asked from", "\(printable(request.address)) (as reported, not verified)"),
                row("asked", "\(request.ageSeconds) s ago"),
            ]
            if let rules = request.rules { lines.append(row("may do", MenuBarText.level(rules.level).lowercased())) }
            lines.append(row("code", printable(request.code)))
        }
        lines += [
            "",
            requests.contains { $0.rules == nil }
                ? "Approving gives that application this Mac's iPhone, within what permissions.json allows."
                : "Approving lets that application do what \"may do\" says. `mirroir-mcp auth access` changes it later.",
            "To approve a request you started yourself, just now, type its code on its page in that browser.",
            "Never read a code out or type it on a page someone sent you: whoever types it gets the access.",
            question,
        ]
        return lines.joined(separator: "\n")
    }

    /// A name the client chose for itself is shown as its claim.
    static func shownName(_ name: String, verified: Bool) -> String {
        verified ? printable(name) : "claims to be \"\(printable(name))\" (not verified)"
    }

    private static func row(_ label: String, _ value: String) -> String {
        "    " + label.padding(toLength: labelWidth, withPad: " ", startingAt: 0) + value
    }

    /// A value a client supplied, safe to print: no control or format character, cut short.
    private static func printable(_ text: String) -> String {
        TerminalText.clean(text, max: TimingConstants.oauthApprovalMaxFieldCharacters)
    }

    private static func count(_ number: Int, _ one: String, _ many: String) -> String {
        "\(number) \(number == 1 ? one : many)"
    }

    /// `seconds` in whole minutes, `1 minute` or `N minutes`.
    static func minutes(_ seconds: Int) -> String {
        count(seconds / secondsPerMinute, "minute", "minutes")
    }
}
