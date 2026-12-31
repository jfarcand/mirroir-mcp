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
// ABOUTME: Tests for what `mirroir-mcp auth approve` shows and sends, with scripted replies and typed lines.
// ABOUTME: The list shows each request's code, only no is ever sent, a client's name cannot write an escape sequence.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class ApprovalPromptTests: XCTestCase {

    /// One run of the prompt over scripted events.
    private final class Script {
        var events: [ApprovalPrompt.Event]
        var sent: [ApprovalRequest] = []
        var shown: [String] = []
        var discarded = 0
        var sendSucceeds = true
        /// Requests whose send fails while the others succeed.
        var unsendable: [ApprovalRequest] = []

        init(_ events: [ApprovalPrompt.Event]) {
            self.events = events
        }

        func run() -> Int32 {
            ApprovalPrompt.run(ApprovalPrompt.Terminal(
                send: { [self] in
                    sent.append($0)
                    return sendSucceeds && !unsendable.contains($0)
                },
                next: { [self] in events.isEmpty ? .channelClosed : events.removeFirst() },
                show: { [self] in shown.append($0) },
                discardTyped: { [self] in discarded += 1 }))
        }
    }

    private func summary(name: String = "Claude", clientID: String = "https://claude.ai/oauth/client.json",
                         redirect: String = "https://claude.ai/api/callback", from address: String = "203.0.113.7",
                         age: Int = 4, code: String = "WDJBMJKL") throws -> ApprovalSummary {
        ApprovalSummary(try ApprovalDeskHarness.request(clientID: clientID, name: name, redirect: redirect),
                        address: address, ageSeconds: age, code: code)
    }

    private let waiting = ApprovalPrompt.Event.reply(.waiting(seconds: 600))
    private let approvedLine = "Approved: the request returning to claude.ai, claims to be \"Claude\" (not verified), "
        + "asked from 203.0.113.7. Its browser page goes on to the application. \(ApprovalPrompt.newAccess)"

    func testTheListIsExactlyThis() throws {
        let script = Script([waiting, .reply(.pending([try summary()])),
                             .reply(.approved(clientName: "Claude", nameIsVerified: false, returnsTo: "claude.ai", address: "203.0.113.7"))])
        XCTAssertEqual(script.run(), 0)
        XCTAssertEqual(script.sent, [.wait])
        XCTAssertEqual(script.shown, [
            """
            Waiting for an application to ask. Open its sign-in page now, or use the one already open.
            This stops by itself in 10 minutes, or with Ctrl-C.
            """,
            """

            1 application is waiting for access to this Mac's iPhone.

              Returns to claude.ai
                name         claims to be "Claude" (not verified)
                client id    https://claude.ai/oauth/client.json
                access to    https://phone.example.com/mcp (mcp)
                asked from   203.0.113.7 (as reported, not verified)
                asked        4 s ago
                may do       look only
                code         WDJB-MJKL

            Approving lets that application do what "may do" says. `mirroir-mcp auth access` changes it later.
            To approve a request you started yourself, just now, type its code on its page in that browser.
            Never read a code out or type it on a page someone sent you: whoever types it gets the access.
            Type no here to refuse every request above.
            """,
            approvedLine,
        ])
    }

    func testTwoRequestsAreBothListedEachWithItsCode() throws {
        let list = [try summary(), try summary(name: "Other", from: "198.51.100.2", age: 61, code: "XRTKLMNP")]
        let script = Script([waiting, .reply(.pending(list))])
        _ = script.run()
        let listing = try XCTUnwrap(script.shown.dropFirst().first)
        XCTAssertTrue(listing.contains("2 applications are waiting"))
        XCTAssertTrue(listing.contains("\n    name         claims to be \"Other\" (not verified)\n"), listing)
        XCTAssertTrue(listing.contains("asked        61 s ago\n    may do       look only\n    code         XRTK-LMNP\n"), listing)
        XCTAssertTrue(listing.contains("asked        4 s ago\n    may do       look only\n    code         WDJB-MJKL\n"), listing)
    }

    func testALoopbackClientIsNotCalledThisMac() throws {
        let local = try summary(name: "Local tool", redirect: "http://127.0.0.1:8123/callback")
        XCTAssertTrue(local.loopbackOnly)
        let listing = ApprovalPrompt.listing([local])
        XCTAssertTrue(listing.contains(
            "  Returns to 127.0.0.1, on the computer where that browser runs (not necessarily this Mac)\n"), listing)
    }

    func testAClientNameCannotWriteAnEscapeSequence() throws {
        let hostile = try summary(name: "Claude\u{1B}[2J\u{1B}[H\nApproved: Claude.\r\u{202E}evil\u{7}",
                                  clientID: "https://evil.example/\u{1B}]0;title\u{7}c.json")
        let script = Script([waiting, .reply(.pending([hostile])),
                             .reply(.approved(clientName: hostile.clientName + "\u{1B}[31m\n", nameIsVerified: false, returnsTo: "evil.example\u{1B}[0m", address: "203.0.113.7\n"))])
        XCTAssertEqual(script.run(), 0)
        for text in script.shown {
            for scalar in text.unicodeScalars where scalar != "\n" {
                XCTAssertFalse(scalar.properties.generalCategory == .control, "a control character reached the terminal")
                XCTAssertFalse(scalar.properties.generalCategory == .format, "a format character reached the terminal")
            }
        }
        let listing = try XCTUnwrap(script.shown.dropFirst().first)
        XCTAssertTrue(listing.contains("\n    name         claims to be \"Claude[2J[HApproved: Claude.evil\" (not verified)\n"),
                      listing)
        XCTAssertEqual(script.shown.last?.contains("\n"), false, "a name cannot start a line of its own")
        let long = try summary(name: String(repeating: "n", count: 5_000))
        XCTAssertEqual(long.clientName.count, TimingConstants.oauthApprovalMaxFieldCharacters)
    }

    func testACodeTypedOnTheMacIsNeverSent() throws {
        let script = Script([
            waiting, .reply(.pending([try summary()])), .line("wdjb-mjkl"), .line("  yes  "), .line(""), .line("   "),
            .reply(.approved(clientName: "Claude", nameIsVerified: false, returnsTo: "claude.ai", address: "203.0.113.7")),
        ])
        XCTAssertEqual(script.run(), 0)
        XCTAssertEqual(script.sent, [.wait], "only no is ever sent")
        XCTAssertEqual(script.shown[2], "Type the code on the request's page, in the browser that opened it, not here. "
            + "Type no here to refuse every request above.")
        XCTAssertEqual(script.shown[3], script.shown[2])
        XCTAssertEqual(script.shown.count, 5, "an empty line is passed over")
        XCTAssertEqual(script.shown.last, approvedLine)
    }

    func testWhatIsTypedBeforeAListIsShownIsNeverSent() throws {
        let script = Script([
            waiting, .line("WDJBMJKL"), .line("no"), .reply(.pending([try summary()])), .reply(.pending([])),
            .line("WDJBMJKL"), .line("no"),
        ])
        XCTAssertEqual(script.run(), 1)
        XCTAssertEqual(script.sent, [.wait], "with no request listed a typed line answers nothing")
        XCTAssertEqual(script.discarded, 1, "what was typed before the list is discarded when the list is shown")
        XCTAssertEqual(script.shown[2], "\nNo application is waiting any more.")
    }

    func testNoRefusesEveryRequest() throws {
        for typed in ["no", "NO", " No "] {
            let script = Script([waiting, .reply(.pending([try summary(), try summary(name: "Other")])), .line(typed),
                                 .reply(.refused(count: 2))])
            XCTAssertEqual(script.run(), 0)
            XCTAssertEqual(script.sent, [.wait, .refuseAll])
            XCTAssertEqual(script.shown.last, "Refused 2 requests.")
        }
    }

    func testEachEndHasItsLineAndItsExitCode() throws {
        let listed = ApprovalPrompt.Event.reply(.pending([try summary()]))
        let ends: [([ApprovalPrompt.Event], Int32, String)] = [
            ([waiting, listed, .reply(.approved(clientName: "Claude", nameIsVerified: false, returnsTo: "claude.ai", address: "203.0.113.7"))], 0, approvedLine),
            ([waiting, listed, .reply(.refused(count: 1))], 0, "Refused 1 request."),
            ([waiting, .reply(.timeLimit)], 1,
             "No request was approved in 10 minutes. Run the command again when you are ready."),
            ([.reply(.busy)], 1, "Another mirroir-mcp auth approve, or the mirroir menu bar app, is already waiting on this Mac."),
            ([waiting, .channelClosed], 1, "serve stopped answering. Nothing was approved."),
            ([waiting, .inputClosed], 1, "The terminal's input ended. Nothing was approved."),
        ]
        for (events, code, line) in ends {
            let script = Script(events)
            XCTAssertEqual(script.run(), code, line)
            XCTAssertEqual(script.shown.last, line)
        }
    }

    func testALineThatCannotBeSentEndsTheRun() throws {
        let unsent = Script([waiting])
        unsent.sendSucceeds = false
        XCTAssertEqual(unsent.run(), 1)
        XCTAssertEqual(unsent.shown, ["serve stopped answering. Nothing was approved."])
    }

    func testANoThatCrossesAnApprovalStillShowsTheApproval() throws {
        let script = Script([waiting, .reply(.pending([try summary()])), .line("no"),
                             .reply(.approved(clientName: "Claude", nameIsVerified: false, returnsTo: "claude.ai", address: "203.0.113.7"))])
        script.unsendable = [.refuseAll]
        XCTAssertEqual(script.run(), 0, "the approval that ended the connection is the outcome")
        XCTAssertEqual(script.shown.last, approvedLine)
    }

    func testANoThatCannotBeSentToAServeThatIsGoneEndsTheRun() throws {
        let script = Script([waiting, .reply(.pending([try summary()])), .line("no"), .channelClosed])
        script.unsendable = [.refuseAll]
        XCTAssertEqual(script.run(), 1)
        XCTAssertEqual(script.shown.last, "serve stopped answering. Nothing was approved.")
    }

    func testTheTerminalRunsAgainstARealSocket() throws {
        let directory = try ApprovalSocketDirectory.make()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = ApprovalSocket.path(in: directory)
        let shown = ApprovalTestLog()
        XCTAssertEqual(ApprovalTerminal.run(opener: ApprovalSocketClient(path: path), readLine: { nil },
                                            show: { shown.append($0) }, discardTyped: {}), 1)
        XCTAssertEqual(shown.lines, [], "with no serve, the reason goes to standard error and nothing else is shown")

        let harness = ApprovalDeskHarness()
        harness.bytes.script(["WDJBMJKL"])
        let server = ApprovalSocketServer(path: path, owner: harness.desk.owner)
        try server.start()
        defer { server.stop() }
        // The keyboard stays open, as a terminal's does: the owner types nothing here.
        let keyboardCloses = DispatchSemaphore(value: 0)
        defer { keyboardCloses.signal() }
        let browser = DispatchQueue(label: "the browser")
        let handles = Collected<String>()
        let code = ApprovalTerminal.run(
            opener: ApprovalSocketClient(path: path),
            readLine: {
                keyboardCloses.wait()
                return nil
            },
            show: { text in
                shown.append(text)
                if text.hasPrefix("Waiting") {
                    browser.async { if let handle = try? harness.open() { handles.add(handle) } }
                } else if text.contains("is waiting for access") {
                    // The owner reads the code on the terminal and types it on the request's page.
                    browser.async {
                        guard let handle = handles.values.first else { return }
                        _ = harness.desk.browser.submit(handle: handle, typed: "wdjb mjkl")
                    }
                }
            },
            discardTyped: {})
        XCTAssertEqual(code, 0)
        XCTAssertTrue(shown.lines.joined().contains("    code         WDJB-MJKL\n"), "the terminal shows the code")
        XCTAssertEqual(shown.lines.last, "Approved: the request returning to app.example.com, claims to be "
            + "\"Example App\" (not verified), asked from \(ApprovalDeskHarness.peer.host). "
            + "Its browser page goes on to the application. \(ApprovalPrompt.newAccess)")
    }
}
