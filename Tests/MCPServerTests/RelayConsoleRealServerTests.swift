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
// ABOUTME: The terminal app against real counterparts: serve's approval socket and desk for the panel's refuse, and a
// ABOUTME: real Pebble for the ACME directory's terms. The display and the Mac's own state stay scripted.

import XCTest
@testable import mirroir_mcp

/// Not named "...IntegrationTests": CI runs `swift test --filter IntegrationTests` for the suite that
/// drives FakeMirroring, in jobs that install no Pebble, and the filter matches on any part of a name.
final class RelayConsoleRealServerTests: XCTestCase {

    private var directory = ""
    private var server: ApprovalSocketServer?

    override func setUpWithError() throws {
        directory = try ApprovalSocketDirectory.make()
    }

    override func tearDown() {
        server?.stop()
        server = nil
        try? FileManager.default.removeItem(atPath: directory)
    }

    func testThePanelRefusesARequestWaitingAtServeAndListensOn() throws {
        let desk = ApprovalDeskHarness()
        let started = ApprovalSocketServer(path: ApprovalSocket.path(in: directory), owner: desk.desk.owner)
        try started.start()
        server = started
        let handle = try desk.open()
        let code = try desk.code(of: handle)

        let harness = ConsoleHarness(approvals: ApprovalSocketClient(path: ApprovalSocket.path(in: directory)))
        harness.set {
            $0.enrolment = ConsoleHarness.enrolled(at: harness.clock)
            $0.agentInstalled = true
        }
        let display = ScriptedConsoleDisplay([
            .when({ $0.screen == .panel && $0.pending.map(\.code) == [code] }, .refuse(row: 0)),
            .when({ $0.screen == .panel && $0.pending.isEmpty && $0.panel?.listening == .on }, .quit),
        ])

        XCTAssertEqual(RelayConsole(dependencies: harness.dependencies()).run(on: display), 0)
        XCTAssertFalse(display.timedOut, "the script ran out of time; screens drawn: \(display.screens)")

        guard case .refused = desk.desk.browser.outcome(handle: handle) else {
            return XCTFail("the request's page was not told it was refused")
        }
        XCTAssertTrue(display.drawn.contains { $0.message?.text == RelayConsoleText.refused("Example App") },
                      "the refusal is said on the panel")
        XCTAssertFalse(display.drawnJSON.contains { $0.contains(code.replacingOccurrences(of: "-", with: "")) },
                       "the code is drawn only in its displayed form")
    }

    func testTheTermsComeFromARealACMEDirectory() throws {
        let pebble = try PebbleHarness(tlsPort: try PebbleHarness.freePort())
        defer {
            pebble.stop()
            pebble.certificates.remove()
        }
        let terms = try ACMETerms.fetch(directoryURL: pebble.directoryURL,
                                        transport: try ACMEURLSessionTransport(trustedCAFile: pebble.trustedCAFile))
        XCTAssertEqual(terms?.hasPrefix("data:text/plain,"), true, "Pebble's terms: \(terms ?? "none")")
    }
}
