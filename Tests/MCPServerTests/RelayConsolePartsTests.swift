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
// ABOUTME: Tests for the pieces around the relay terminal app: the manual steps, the C ABI's action and error codes,
// ABOUTME: when a screen can be drawn, the doctor line, and each pairing event's text, unchanged from `relay enroll`.

import XCTest
@testable import mirroir_mcp

final class RelayConsolePartsTests: XCTestCase {

    func testTheManualStepsAreTheseCommands() {
        XCTAssertEqual(RelayConsoleText.manualSteps(), """
            The relay terminal app needs a terminal, and a build of mirroir-mcp that links it.
            These steps do the same:

              1. mirroir-mcp relay enroll --relay https://relay.mirroir.dev
                 It shows a code to type on the relay's site, then the address of this Mac.
              2. mirroir-mcp install-agent --public-url https://<host> --relay --acme-agree-tos --start
                 With --acme-agree-tos you agree to Let's Encrypt's terms of service.
              3. mirroir-mcp relay status
              4. Add https://<host>/mcp as a connector in Claude or ChatGPT.
              5. mirroir-mcp auth approve, and type the code it shows on the connector's page.
            """)
        XCTAssertTrue(RelayConsoleText.manualSteps(hostname: "h.relay.mirroir.dev")
            .contains("4. Add https://h.relay.mirroir.dev/mcp as a connector"))
    }

    func testEveryManualStepIsACommandLineItsCommandAccepts() throws {
        XCTAssertEqual(try RelayCommand.parseArguments(["enroll", "--relay", RelayConsoleText.defaultRelayURL]),
                       .enrol(.init(endpoint: try RelayEndpoint(RelayConsoleText.defaultRelayURL), token: .environment,
                                    caFile: nil, newKey: false)))
        let agent = try InstallAgentCommand.parseArguments(
            ["--public-url", "https://h.relay.mirroir.dev", "--relay", "--acme-agree-tos", "--start"])
        XCTAssertTrue(agent.start)
        XCTAssertNotNil(agent.relay?.certificate)
        XCTAssertEqual(try RelayCommand.parseArguments(["status"]), .status)
        XCTAssertEqual(try AuthCommand.parse(["approve"]), .approve)
    }

    func testRelayWithNoVerbAndNoScreenIsTheManualSteps() throws {
        XCTAssertEqual(try RelayCommand.perform(.console, environment: RelayCommand.Environment()),
                       RelayConsoleText.manualSteps())
    }

    func testTheActionTableOfTheCABI() {
        let table: [(UInt32, UInt32, RelayConsoleAction)] = [
            (0, 0, .none), (1, 0, .quit), (2, 0, .recheck), (3, 2, .openFix(row: 2)), (4, 0, .openPairPage),
            (5, 0, .confirmYes), (6, 0, .confirmNo), (7, 0, .acceptTerms), (8, 0, .openTerms),
            (9, 1, .refuse(row: 1)), (10, 3, .remove(row: 3)), (11, 0, .copy(.code)), (11, 1, .copy(.mcpURL)),
            (11, 7, .none), (11, 2, .copy(.link)), (12, 3, .failed(code: 3)),
            (13, 0x71, .key(.character("q"))), (13, 0xE9, .key(.character("é"))), (13, 0x110000, .key(.up)),
            (13, 0x110001, .key(.down)), (13, 0x110002, .key(.enter)), (13, 0x110003, .key(.escape)),
            (13, 0x110004, .key(.backspace)), (13, 0x110005, .none), (13, 0xD800, .none), (14, 0, .none), (UInt32.max, 9, .none),
        ]
        for (kind, index, action) in table {
            XCTAssertEqual(RelayConsoleAction(kind: kind, index: index), action, "kind \(kind) index \(index)")
        }
    }

    func testTheErrorCodesOfTheCABI() {
        XCTAssertEqual(RelayConsoleDisplayError(code: 1, message: "m"), .notATerminal)
        XCTAssertEqual(RelayConsoleDisplayError(code: 2, message: "m"), .dumbTerminal)
        XCTAssertEqual(RelayConsoleDisplayError(code: 3, message: "m"), .terminal("m"))
        XCTAssertEqual(RelayConsoleDisplayError(code: 4, message: "m"), .refusedState("m"))
        XCTAssertEqual(RelayConsoleDisplayError(code: 5, message: "m"), .refusedState("m"))
        XCTAssertEqual(RelayConsoleDisplayError(code: 6, message: "m"), .notOpen)
        XCTAssertEqual(RelayConsoleDisplayError(code: 7, message: "m"), .alreadyOpen)
        XCTAssertEqual(RelayConsoleDisplayError(code: 8, message: "m"), .unknown(code: 8, message: "m"))
        XCTAssertTrue(RelayConsoleDisplayError.terminal("m").endsDisplay)
        XCTAssertFalse(RelayConsoleDisplayError.refusedState("m").endsDisplay)
    }

    func testAScreenIsDrawnOnlyOnTwoTerminalsAndATerm() {
        let xterm = ["TERM": "xterm-256color"]
        XCTAssertTrue(RelayConsoleDisplay.canDraw(environment: xterm, isTerminal: { _ in true }))
        XCTAssertFalse(RelayConsoleDisplay.canDraw(environment: ["TERM": "dumb"], isTerminal: { _ in true }))
        XCTAssertFalse(RelayConsoleDisplay.canDraw(environment: [:], isTerminal: { _ in true }))
        XCTAssertFalse(RelayConsoleDisplay.canDraw(environment: xterm, isTerminal: { $0 != STDOUT_FILENO }),
                       "piped output")
        XCTAssertFalse(RelayConsoleDisplay.canDraw(environment: xterm, isTerminal: { $0 != STDIN_FILENO }),
                       "input from /dev/null")
    }

    func testTheDoctorLinePassesLinkedOrNot() {
        let linked = RelayTUICheck.run(isLinked: true)
        let stub = RelayTUICheck.run(isLinked: false)
        XCTAssertEqual(linked.status, .passed)
        XCTAssertEqual(stub.status, .passed)
        XCTAssertTrue(linked.detail.hasPrefix("linked"))
        XCTAssertTrue(stub.detail.hasPrefix("not linked"))
        #if RELAY_TUI
        XCTAssertTrue(RelayConsoleDisplay.isLinked)
        #else
        XCTAssertFalse(RelayConsoleDisplay.isLinked)
        XCTAssertNil(RelayConsoleDisplay.make())
        #endif
    }

    func testEachPairingEventPrintsTheTextRelayEnrollAlwaysPrinted() {
        let code = RelayPairingProgress.codeShown(host: "relay.example", uri: "https://relay.example/pair",
                                                  code: "WDJB-MJHT", lifetime: 600, fingerprint: "SHA256:abc")
        XCTAssertEqual(code.cliText, """
            Pair this Mac with your account at relay.example.

              1. Open   https://relay.example/pair   and sign in.
              2. Type this code:   WDJB-MJHT
              3. Check that the page shows this fingerprint:   SHA256:abc

            The code is good for 10 minutes. Waiting for you to approve it there.
            """)
        XCTAssertEqual(RelayPairingProgress.startRefused(status: 429, wait: 30).cliText,
                       "The relay is limiting requests. There is no code yet. Next try in 30 s.")
        XCTAssertEqual(RelayPairingProgress.storedWait(wait: 43).cliText,
                       "The relay asked this Mac to wait. Next try in 43 s.")
        XCTAssertEqual(RelayPairingProgress.pollUnreachable(wait: 20).cliText,
                       "The relay could not be reached. Next try in 20 s. The code above is still good.")
        XCTAssertEqual(RelayPairingProgress.pollRefused(status: 503, wait: 20).cliText,
                       "The relay cannot answer for the moment. Next try in 20 s. "
                           + "The code above is still good: do not type it again.")
        XCTAssertEqual(RelayPairingProgress.pollOutlasted(status: 429, wait: 900, endsIn: 300, after: "14:05").cliText,
                       RelayPairingText.pollOutlasted(status: 429, wait: 900, endsIn: 300, after: "14:05"))
    }

    func testTheTypedYesIsTheOnlyYesOnTheCommandLine() {
        let question = RelayPairingConfirmation(account: "ada", provider: "GitHub", host: "relay.example", timeout: 7)
        var asked: [(String, TimeInterval)] = []
        func answer(_ typed: String?) -> Bool? {
            RelayPairingConfirmation.typedYes { prompt, timeout in
                asked.append((prompt, timeout))
                return typed
            }(question)
        }
        XCTAssertEqual(answer(" YES \n"), true)
        XCTAssertEqual(answer("y"), false)
        XCTAssertEqual(answer(""), false)
        XCTAssertNil(answer(nil))
        XCTAssertEqual(asked.first?.0, RelayPairingText.confirmation(accountName: "ada", provider: "GitHub",
                                                                      host: "relay.example"))
        XCTAssertEqual(asked.first?.1, 7)
    }
}
