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
// ABOUTME: The relay terminal app's flow against a scripted display: the snapshot each step draws, and what each action does.
// ABOUTME: refuse sends refuse(code:) for its row, remove revokes its grant, confirm_no ends the pairing, the wait restarts itself.

import XCTest
@testable import mirroir_mcp

final class RelayConsoleTests: XCTestCase {

    private func run(_ harness: ConsoleHarness, _ display: ScriptedConsoleDisplay) -> Int32 {
        let code = RelayConsole(dependencies: harness.dependencies()).run(on: display)
        XCTAssertFalse(display.timedOut, "the script ran out of time; screens drawn: \(display.screens)")
        return code
    }

    func testSetupWalksEveryStepToThePanel() throws {
        let claude = try ConsoleHarness.request("Claude", code: "K7QF-3WNA", redirect: "https://claude.ai/api/callback")
        let channel = ScriptedApprovalChannel([.waiting(seconds: 600), .pending([claude])])
        let harness = ConsoleHarness(approvals: ScriptedApprovalOpener([channel]))
        harness.set { $0.gatePairing = true }
        let display = ScriptedConsoleDisplay([
            .when({ $0.screen == .pair && $0.pair != nil }, .copy(.code)),
            .on(.confirm, .confirmYes),
            .when({ $0.screen == .terms && $0.terms != nil }, .acceptTerms),
            .on(.connect, .copy(.mcpURL)),
            .when({ $0.screen == .panel && !$0.pending.isEmpty }, .quit),
        ])

        XCTAssertEqual(run(harness, display), 0)

        // Between the yes and the end of the enrolment the Pair screen shows again, naming who
        // approved. A draw may or may not fall in that moment, so it is checked apart.
        let isEnrolling: (RelayConsoleSnapshot) -> Bool = { $0.screen == .pair && $0.pair?.approvedBy != nil }
        XCTAssertTrue(display.drawn.filter(isEnrolling).allSatisfy { $0.pair?.approvedBy == "ada@example.com" })
        let drawn = display.drawn.filter { !isEnrolling($0) }
        XCTAssertEqual(ScriptedConsoleDisplay.screens(of: drawn),
                       [.checks, .pair, .confirm, .terms, .start, .connect, .panel])
        let checks = try XCTUnwrap(drawn.first { $0.screen == .checks })
        XCTAssertEqual(checks.rail.map(\.status), [.current, .todo, .todo, .todo, .todo])
        XCTAssertEqual(checks.checks.last?.detail, RelayConsoleText.relayNotPaired)

        let pair = try XCTUnwrap(drawn.last { $0.screen == .pair }?.pair)
        XCTAssertEqual(pair.uri, ConsoleHarness.pairURI)
        XCTAssertEqual(pair.code, ConsoleHarness.pairCode)
        XCTAssertEqual(pair.fingerprint, ConsoleHarness.fingerprint)
        XCTAssertEqual(pair.expiresAt, RelayConsoleSnapshot.epochSeconds(harness.clock) + 600)
        XCTAssertEqual(pair.notice, RelayPairingText.pollUnreachable(wait: 20))

        let confirm = try XCTUnwrap(drawn.first { $0.screen == .confirm }?.confirm)
        XCTAssertEqual(confirm, .init(account: "ada@example.com", provider: "GitHub", host: "relay.mirroir.dev",
                                      expiresAt: RelayConsoleSnapshot.epochSeconds(harness.clock) + 5))
        XCTAssertEqual(harness.read(\.answers), [true])

        let terms = try XCTUnwrap(drawn.first { $0.screen == .terms && $0.terms != nil }?.terms)
        XCTAssertEqual(terms, .init(hostname: ConsoleHarness.hostname, termsURL: ConsoleHarness.termsURL))
        XCTAssertEqual(harness.read(\.installs), [ConsoleHarness.hostname])

        let start = try XCTUnwrap(drawn.last { $0.screen == .start })
        XCTAssertEqual(start.start?.agent.status, .ok)
        XCTAssertEqual(start.start?.tunnel.status, .ok)
        XCTAssertEqual(start.start?.certificate.status, .ok)
        XCTAssertEqual(start.checks.map(\.name), ["Accessibility"])

        let mcpURL = "https://\(ConsoleHarness.hostname)/mcp"
        XCTAssertEqual(drawn.first { $0.screen == .connect }?.mcpURL, mcpURL)
        XCTAssertEqual(harness.read(\.copied), [ConsoleHarness.pairCode, mcpURL])

        let panel = try XCTUnwrap(drawn.last { $0.screen == .panel })
        XCTAssertEqual(panel.rail, [])
        XCTAssertEqual(panel.pending, [.init(client: "Claude", host: "claude.ai", ageS: 3, code: "K7QF-3WNA",
                                       address: "203.0.113.7")])
        XCTAssertEqual(panel.panel?.listening, .on)
        XCTAssertEqual(channel.sent.first, .wait)

        for json in display.drawnJSON {
            XCTAssertFalse(json.contains(ConsoleHarness.enrolmentToken))
            XCTAssertFalse(json.contains(ConsoleHarness.deviceCode))
        }
    }

    func testConfirmNoEndsThePairingAndEnrolsNothing() {
        let harness = ConsoleHarness()
        let display = ScriptedConsoleDisplay([
            .on(.confirm, .confirmNo),
            .when({ $0.screen == .checks && $0.message?.kind == .error }, .quit),
        ])

        XCTAssertEqual(run(harness, display), 0)

        XCTAssertEqual(harness.read(\.answers), [false])
        XCTAssertNil(harness.read(\.enrolment))
        XCTAssertEqual(harness.read(\.installs), [])
        XCTAssertEqual(display.drawn.last?.message?.text,
                       RelayPairingText.notConfirmed + " " + RelayConsoleText.recheckToRetry)
        XCTAssertFalse(display.screens.contains(.terms))
    }

    func testRecheckAfterAFailedPairingPairsAgain() {
        let harness = ConsoleHarness()
        let display = ScriptedConsoleDisplay([
            .on(.confirm, .confirmNo),
            .when({ $0.screen == .checks && $0.message?.kind == .error }, .recheck),
            .on(.confirm, .confirmYes),
            .when({ $0.screen == .terms && $0.terms != nil }, .quit),
        ])

        XCTAssertEqual(run(harness, display), 0)

        XCTAssertEqual(harness.read(\.answers), [false, true])
    }

    func testAFailedCheckStopsThisMacAndOpenFixOpensOnlyALink() {
        let harness = ConsoleHarness()
        harness.set { $0.macFail = true }
        let display = ScriptedConsoleDisplay([
            .on(.checks, .openFix(row: 2)),
            .on(.checks, .openFix(row: 99)),
            .on(.checks, .quit),
        ])

        XCTAssertEqual(run(harness, display), 0)

        // The failing device key check has no link; nothing is opened for it or for a row that is not there.
        XCTAssertEqual(harness.read(\.opened), [])
        XCTAssertEqual(display.screens, [.checks], "a failed check stops the setup on This Mac")
    }

    func testOpenFixOpensThePaneOfTheAgentsMissingGrant() {
        let harness = enrolledHarness(ScriptedApprovalOpener([]))
        harness.set {
            $0.agentInstalled = false
            $0.health = RelayAgentHealth.report(text: "Issues detected\n\n[ok] Accessibility: allowed\n"
                + CaptureHealthLine.line(captureMs: 0, captured: false, miss: nil, screenRecordingGranted: false,
                                         grantee: nil))
        }
        let display = ScriptedConsoleDisplay([
            .when({ $0.screen == .terms && $0.terms != nil }, .acceptTerms),
            .when({ $0.screen == .start && $0.checks.count == 2 }, .openFix(row: 1)),
            .on(.start, .quit),
        ])

        XCTAssertEqual(run(harness, display), 0)

        XCTAssertEqual(harness.read(\.opened), [PermissionGuidance.Pane.screenRecording.url])
    }

    func testAPhoneThatIsNotConnectedDoesNotHoldTheStartStep() {
        let harness = enrolledHarness(ScriptedApprovalOpener([]))
        harness.set {
            $0.agentInstalled = false
            $0.health = RelayAgentHealth.report(text: "[ok] Accessibility: allowed\n"
                + "[FAIL] 'iPhone Mirroring' is not running: open it")
        }
        let display = ScriptedConsoleDisplay([
            .when({ $0.screen == .terms && $0.terms != nil }, .acceptTerms),
            .on(.connect, .quit),
        ])

        XCTAssertEqual(run(harness, display), 0)
        XCTAssertEqual(display.screens.suffix(2), [.start, .connect])
    }

    func testPairPageAndTermsOpenTheirAddresses() {
        let harness = ConsoleHarness()
        harness.set { $0.gatePairing = true }
        let display = ScriptedConsoleDisplay([
            .when({ $0.screen == .pair && $0.pair != nil }, .openPairPage),
            .on(.confirm, .confirmYes),
            .when({ $0.screen == .terms && $0.terms != nil }, .openTerms),
            .on(.terms, .quit),
        ])

        XCTAssertEqual(run(harness, display), 0)

        XCTAssertEqual(harness.read(\.opened), [ConsoleHarness.pairURI, ConsoleHarness.termsURL])
        XCTAssertEqual(harness.read(\.installs), [], "opening the terms is not accepting them")
    }

    func testAMacWithAnAllowedClientGoesFromStartToThePanel() {
        let harness = enrolledHarness(ScriptedApprovalOpener([]))
        harness.set {
            $0.agentInstalled = false
            $0.allowedRows = [.init(id: "grant-claude", client: "Claude", host: "claude.ai", since: "Dec 3",
                             created: "Dec 3", renewed: "Dec 3", ends: "Dec 3")]
        }
        let display = ScriptedConsoleDisplay([
            .when({ $0.screen == .terms && $0.terms != nil }, .acceptTerms),
            .when({ $0.screen == .connect || $0.screen == .panel }, .quit),
        ])

        XCTAssertEqual(run(harness, display), 0)
        XCTAssertEqual(display.screens.suffix(2), [.start, .panel], "an allowed client has no reason to ask again")
    }

    func testRefuseSendsTheCodeOfItsRowAndRemoveRevokesTheGrantOfItsRow() throws {
        let claude = try ConsoleHarness.request("Claude", code: "K7QF-3WNA", redirect: "https://claude.ai/api/callback")
        let chatGPT = try ConsoleHarness.request("ChatGPT", code: "P2XM-8RDC", redirect: "https://chatgpt.com/cb")
        let channel = ScriptedApprovalChannel([.waiting(seconds: 600), .pending([claude, chatGPT])])
        let harness = enrolledHarness(ScriptedApprovalOpener([channel]))
        harness.set {
            $0.allowedRows = [
                .init(id: "grant-claude", client: "Claude", host: "claude.ai", since: "Dec 3",
                             created: "Dec 3", renewed: "Dec 3", ends: "Dec 3"),
                .init(id: "grant-chatgpt", client: "ChatGPT", host: "chatgpt.com", since: "Dec 16",
                             created: "Dec 16", renewed: "Dec 16", ends: "Dec 16"),
            ]
        }
        let display = ScriptedConsoleDisplay([
            .when({ $0.screen == .panel && $0.pending.count == 2 }, .refuse(row: 1)),
            .on(.panel, .remove(row: 1)),
            .on(.panel, .remove(row: 5)),
            .on(.panel, .quit),
        ])

        XCTAssertEqual(run(harness, display), 0)

        XCTAssertEqual(channel.sent, [.wait, .refuse(code: "P2XM-8RDC")])
        XCTAssertEqual(harness.read(\.revoked), ["grant-chatgpt"])
        XCTAssertEqual(display.screens, [.panel], "an enrolled Mac whose agent runs the relay opens on the panel")
    }

    func testThePanelFollowsThePhoneByItself() {
        let harness = enrolledHarness(ScriptedApprovalOpener([]))
        let paused = RelayConsoleSnapshot.Row(status: .info, detail: RelayConsoleText.phoneNotConnected, note: "Timed Out")
        let connected = RelayConsoleSnapshot.Row(status: .ok, detail: RelayConsoleText.phoneConnected)
        harness.set { $0.phones = [paused, paused, paused, connected] }
        let display = ScriptedConsoleDisplay([
            .when({ $0.panel?.phone == paused }, .none),
            .when({ $0.panel?.phone == connected }, .quit),
        ])

        XCTAssertEqual(run(harness, display), 0)
    }

    func testThePanelListensAgainWhenAWaitEnds() {
        let first = ScriptedApprovalChannel([.waiting(seconds: 600), .timeLimit])
        let second = ScriptedApprovalChannel([.busy])
        let third = ScriptedApprovalChannel([.waiting(seconds: 600)])
        let opener = ScriptedApprovalOpener([first, second, nil, third])
        let harness = enrolledHarness(opener)
        // Long enough for a busy and an absent serve to be drawn before the next try.
        harness.set { $0.approvalRetry = 0.2 }
        let display = ScriptedConsoleDisplay([
            .when({ _ in opener.opens >= 4 }, .none),
            .when({ $0.panel?.listening == .on && opener.channels.count == 3 }, .quit),
        ])

        XCTAssertEqual(run(harness, display), 0)

        XCTAssertEqual(opener.channels.map { $0.sent.first }, [.wait, .wait, .wait])
        let listening = display.drawn.compactMap { $0.panel?.listening }
        XCTAssertTrue(listening.contains(.busy), "busy is shown: \(listening)")
        XCTAssertTrue(listening.contains(.noServe), "no serve is shown: \(listening)")
    }

    func testATerminalFailureEndsWithOne() {
        let display = ScriptedConsoleDisplay([.on(.checks, .failed(code: 3))])
        XCTAssertEqual(run(ConsoleHarness(), display), 1)
    }

    func testAFailedInstallIsShownAndRetriedByRecheck() {
        let harness = enrolledHarness(ScriptedApprovalOpener([]))
        harness.set {
            $0.agentInstalled = false
            $0.installOutcome = InstallAgentOutcome(exitCode: 1, standardError: "Error: codesign refused")
        }
        let display = ScriptedConsoleDisplay([
            .when({ $0.screen == .terms && $0.terms != nil }, .acceptTerms),
            .when({ $0.start?.agent.status == .fail }, .recheck),
            .when({ _ in harness.read(\.installs).count == 2 }, .quit),
        ])

        XCTAssertEqual(run(harness, display), 0)

        let failed = display.drawn.first { $0.start?.agent.status == .fail }
        XCTAssertEqual(failed?.start?.agent.detail, "Error: codesign refused")
        XCTAssertEqual(failed?.message?.kind, .error)
    }

    // MARK: - Without a screen

    func testNoDisplayPrintsTheManualSteps() {
        var printed: [String] = []
        let code = RelayConsole.run(display: nil, dependencies: ConsoleHarness().dependencies(),
                                    output: { printed.append($0) }, installSignals: { XCTFail("no screen, no signals") })
        XCTAssertEqual(code, 0)
        XCTAssertEqual(printed, [RelayConsoleText.manualSteps()])
    }

    func testADisplayThatWillNotOpenPrintsTheManualStepsWithTheEnrolledHost() {
        let harness = enrolledHarness(ScriptedApprovalOpener([]))
        let display = ScriptedConsoleDisplay([])
        display.openError = .abiMismatch(linked: 2, expected: 1)
        var printed: [String] = []
        let code = RelayConsole.run(display: display, dependencies: harness.dependencies(),
                                    output: { printed.append($0) }, installSignals: {})
        XCTAssertEqual(code, 0)
        XCTAssertEqual(printed, [RelayConsoleText.manualSteps(hostname: ConsoleHarness.hostname)])
        XCTAssertEqual(display.drawn, [])
    }

    func testAnOpenDisplayIsRestoredBySignalsUntilItCloses() {
        let harness = ConsoleHarness()
        var signalsInstalled = 0
        let display = ScriptedConsoleDisplay([
            .when({ _ in
                RelayConsoleDisplay.restoreOpen()
                return true
            }, .quit),
        ])
        let code = RelayConsole.run(display: display, dependencies: harness.dependencies(), output: { _ in },
                                    installSignals: { signalsInstalled += 1 })
        XCTAssertEqual(code, 0)
        XCTAssertEqual(signalsInstalled, 1)
        XCTAssertEqual(display.restoreCount, 1, "restoreOpen reaches the display while it is open")
        RelayConsoleDisplay.restoreOpen()
        XCTAssertEqual(display.restoreCount, 1, "and not after it closed")
        XCTAssertFalse(DebugLog.fileOnly, "stderr is given back with the terminal")
    }

    private func enrolledHarness(_ approvals: ScriptedApprovalOpener) -> ConsoleHarness {
        let harness = ConsoleHarness(approvals: approvals)
        harness.set {
            $0.enrolment = ConsoleHarness.enrolled(at: harness.clock)
            $0.agentInstalled = true
        }
        return harness
    }
}
