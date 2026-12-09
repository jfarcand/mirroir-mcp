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
// ABOUTME: `relay enroll` with no token, end to end against a scripted exchange and a scripted relay: pair, confirm, then ENROL.
// ABOUTME: Covers what is checked before any request, what the confirmation takes for a yes, and which token reaches the relay.

import Foundation
import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class RelayEnrolPairingTests: XCTestCase {

    private var directory = ""

    override func setUp() {
        directory = NSTemporaryDirectory() + "relay-enrol-pairing-\(UUID().uuidString)"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: directory)
    }

    private func harness(_ answers: [RelayPairingExchangeResult]) -> PairingCommandHarness {
        PairingCommandHarness(directory: directory, answers: answers)
    }

    /// A harness whose pairing is approved and whose relay takes the token the pairing delivers.
    private func approved(name: String = "octocat", tokenLifetime: Int = 600) throws -> PairingCommandHarness {
        let harness = harness([try PairingAnswers.fixtureGrant(), PairingAnswers.pending,
                               try PairingAnswers.fixtureApproval(name: name, expiresIn: tokenLifetime)])
        harness.relay.allow(token: Array(try RelayPairingFixtures.pairing(.enrolmentToken).utf8))
        return harness
    }

    private func failure(_ harness: PairingCommandHarness, _ action: RelayCommand.Action? = nil,
                         file: StaticString = #filePath, line: UInt = #line) -> Error? {
        do {
            _ = try harness.perform(action)
            XCTFail("the command did not fail", file: file, line: line)
            return nil
        } catch {
            return error
        }
    }

    func testEnrolWithoutATokenPairsThenEnrols() throws {
        let harness = try approved()
        harness.onAsk = {
            XCTAssertEqual(harness.exchange.closeCount, 1, "the pairing's connection is closed before the question")
            XCTAssertTrue(harness.dialer.transports.isEmpty, "no tunnel is dialled before the yes")
        }
        let output = try harness.perform()
        XCTAssertTrue(output.contains("https://\(TestRelay.deviceHostname)"), output)
        XCTAssertEqual(harness.exchange.posts.map(\.path), [.deviceAuthorization, .token, .token])
        let sent = try URLFormCodec.decode(body: harness.exchange.posts[0].form)
        XCTAssertEqual(sent["device_name"], "studio (Mac mini)")
        XCTAssertEqual(sent["device_public_key"], OAuthSecret.base64URL(try XCTUnwrap(harness.keyStore.current).publicKey))
        XCTAssertEqual(harness.prompts.values, ["""
            The relay says this pairing was approved by:

                octocat (github), at \(TestRelay.hostname)

            The relay supplies that name; this Mac cannot check it.
            Pair this Mac with that account? Type yes to pair:\u{20}
            """])
        XCTAssertEqual(try RelayEnrolmentStore.load(from: directory)?.deviceHostname, TestRelay.deviceHostname)
        XCTAssertEqual(Array(harness.transcript.logged.suffix(2)), [
            "pairing approved at the relay; asking for the confirmation here", "pairing confirmed; enrolling",
        ])
    }

    func testTheFixturesTokenReachesAUTHUnchanged() throws {
        let harness = try approved()
        _ = try harness.perform()
        XCTAssertEqual(harness.relay.presentedTokens, [Array(try RelayPairingFixtures.pairing(.enrolmentToken).utf8)])
    }

    func testTheKeyIsStoredBeforeTheFirstRequest() throws {
        let harness = try approved()
        harness.exchange.onPost = { number in
            if number == 0 { XCTAssertEqual(harness.keyStore.events, ["create active"]) }
        }
        _ = try harness.perform()
        XCTAssertEqual(harness.keyStore.events, ["create active"])
    }

    func testNoOrNoAnswerAtTheConfirmationEnrolsNothing() throws {
        for answer in ["no", "", "y", "yes please", "oui", "yes\u{0}"] as [String?] + [nil] {
            let harness = try approved()
            harness.answer = answer
            let expected: RelayCommand.Failure = answer == nil ? .noAnswer(seconds: 600) : .notConfirmed
            XCTAssertEqual(failure(harness) as? RelayCommand.Failure, expected, answer ?? "no answer")
            XCTAssertTrue(harness.dialer.transports.isEmpty, "the tunnel is never dialled")
            XCTAssertTrue(harness.relay.presentedTokens.isEmpty)
            XCTAssertNil(try RelayEnrolmentStore.load(from: directory))
            XCTAssertEqual(harness.transcript.logged.last, "pairing not confirmed; nothing enrolled")
        }
        XCTAssertEqual(RelayCommand.Failure.notConfirmed.localizedDescription, "Not confirmed. Nothing was enrolled.")
        for answer in ["yes", " YES \n", "Yes"] {
            let harness = try approved()
            harness.answer = answer
            XCTAssertNoThrow(try harness.perform(), answer)
            try FileManager.default.removeItem(atPath: directory)
        }
    }

    func testTheConfirmationWaitsTheTokensLifetime() throws {
        let harness = try approved(tokenLifetime: 120)
        harness.answer = nil
        let failed = failure(harness)
        XCTAssertEqual(harness.promptTimeouts.values, [120])
        XCTAssertEqual(failed as? RelayCommand.Failure, .noAnswer(seconds: 120))
        XCTAssertEqual(failed?.localizedDescription, "No answer in 2 minutes. Nothing was enrolled.")
    }

    func testARelayThatNamesAnotherHostEnrolsNothing() throws {
        let harness = harness([try PairingAnswers.fixtureGrant(),
                               try PairingAnswers.fixtureApproval(host: "tunnel.other.example")])
        let failed = failure(harness)
        XCTAssertEqual(failed as? RelayPairer.Failure, .ended(.relayNamedAnotherHost, host: TestRelay.hostname))
        XCTAssertFalse(failed?.localizedDescription.contains("other.example") ?? true)
        XCTAssertTrue(harness.prompts.values.isEmpty, "nothing is asked")
        XCTAssertTrue(harness.dialer.transports.isEmpty)
    }

    func testAStoppedPairingShowsTheStatus() throws {
        for (status, shown) in [(403, "HTTP 403"), (404, "HTTP 404"), (500, "HTTP 500"), (400, "HTTP 400")] {
            let harness = harness([try PairingAnswers.fixtureGrant(), PairingAnswers.reply(status)])
            XCTAssertEqual(failure(harness)?.localizedDescription, "The pairing failed: the relay answered \(shown).")
            XCTAssertTrue(harness.dialer.transports.isEmpty)
        }
    }

    func testAnEnrolledMacRefusesToPair() throws {
        let url = "https://\(TestRelay.hostname)"
        try RelayEnrolmentStore.save(
            RelayEnrolment(relayURL: url, deviceHostname: TestRelay.deviceHostname, trustedCAFile: nil,
                           keyThumbprint: "unknown", enrolledAt: Date()), to: directory)
        let harness = try approved()
        let failed = failure(harness)
        XCTAssertEqual(failed as? RelayCommand.Failure, .alreadyEnrolled(url: url, hostname: TestRelay.deviceHostname))
        XCTAssertEqual(failed?.localizedDescription, "This Mac is already enrolled with \(url) as "
            + "\(TestRelay.deviceHostname). After a revocation, run the command again with --new-key.")
        XCTAssertTrue(harness.exchange.posts.isEmpty, "nothing is sent")
        XCTAssertTrue(harness.exchangesOpened.values.isEmpty)
        XCTAssertTrue(harness.keyStore.events.isEmpty, "no key is made")
    }

    func testNewKeyPairsWithTheCandidateKey() throws {
        let harness = try approved()
        let active = try harness.keyStore.createKey(.active)
        try RelayEnrolmentStore.save(
            RelayEnrolment(relayURL: "https://\(TestRelay.hostname)", deviceHostname: "old.relay.example",
                           trustedCAFile: nil, keyThumbprint: RelayTunnelSignature.thumbprintText(of: active),
                           enrolledAt: Date()), to: directory)
        harness.onAsk = {
            XCTAssertEqual(harness.keyStore.events, ["create active", "create candidate"],
                           "the old key is kept until the relay has accepted the new one")
        }
        _ = try harness.perform(try harness.action(newKey: true))
        let sent = try URLFormCodec.decode(body: harness.exchange.posts[0].form)
        let promoted = try XCTUnwrap(harness.keyStore.current)
        XCTAssertNotEqual(promoted.publicKey, active.publicKey)
        XCTAssertEqual(sent["device_public_key"], OAuthSecret.base64URL(promoted.publicKey))
        XCTAssertEqual(harness.keyStore.events, ["create active", "create candidate", "promote"])
        XCTAssertEqual(try RelayEnrolmentStore.load(from: directory)?.deviceHostname, TestRelay.deviceHostname)
    }

    func testWithoutATerminalItFailsBeforeAnyRequest() throws {
        let harness = try approved()
        harness.isTerminal = false
        let failed = failure(harness)
        XCTAssertEqual(failed as? RelayCommand.Failure, .noTerminalToPair)
        XCTAssertEqual(failed?.localizedDescription, "No enrolment token was given, and pairing needs a terminal. "
            + "Run the command in a terminal, or give --token <token>, --token-stdin or MIRROIR_RELAY_TOKEN.")
        XCTAssertTrue(harness.exchangesOpened.values.isEmpty)
        XCTAssertTrue(harness.dialersMade.values.isEmpty)
        XCTAssertTrue(harness.keyStore.events.isEmpty)
    }

    func testAnEmptyTokenKeepsTodaysError() throws {
        let sources: [(RelayCommand.TokenSource, [String: String])] = [
            (.environment, [RelayCommand.tokenVariable: ""]), (.environment, [RelayCommand.tokenVariable: "  "]),
            (.standardInput, [:]), (.argument(" "), [:]),
        ]
        for (source, variables) in sources {
            let harness = try approved()
            harness.variables = variables
            harness.standardInput = ""
            XCTAssertEqual(failure(harness, try harness.action(token: source)) as? RelayCommand.Failure, .noToken,
                           "\(source)")
            XCTAssertTrue(harness.exchangesOpened.values.isEmpty, "an empty token does not pair")
        }
        XCTAssertEqual(RelayCommand.Failure.noToken.localizedDescription,
                       "No enrolment token: give --token <token>, pipe it with --token-stdin, or set MIRROIR_RELAY_TOKEN.")
    }

    func testAPortOtherThan443RefusesBeforeAnyRequest() throws {
        let harness = try approved()
        let failed = failure(harness, try harness.action(url: "https://\(TestRelay.hostname):8443"))
        XCTAssertEqual(failed as? RelayCommand.Failure,
                       .pairingNeedsPort443(url: "https://\(TestRelay.hostname):8443"))
        XCTAssertEqual(failed?.localizedDescription, "Pairing needs a relay on port 443, and "
            + "https://\(TestRelay.hostname):8443 names another. Enrol with a token: --token-stdin, --token <token> "
            + "or MIRROIR_RELAY_TOKEN.")
        XCTAssertTrue(harness.exchangesOpened.values.isEmpty)
        XCTAssertTrue(harness.keyStore.events.isEmpty)
        let explicit = try approved()
        XCTAssertNoThrow(try explicit.perform(try explicit.action(url: "https://\(TestRelay.hostname):443")))
    }

    func testTheAccountNameIsShownWithoutControlCharacters() throws {
        let harness = try approved(name: "octo\u{1b}[2Jcat\r\nPair? Type yes:\u{202E}\u{7}")
        _ = try harness.perform()
        let prompt = try XCTUnwrap(harness.prompts.values.first)
        XCTAssertTrue(prompt.contains("    octo[2JcatPair? Type yes: (github), at \(TestRelay.hostname)\n"), prompt)
        XCTAssertFalse(prompt.unicodeScalars.contains { $0.value == 0x1b || $0.value == 0x07 || $0.value == 0x202E })
        XCTAssertEqual(prompt.components(separatedBy: "\n").count, 6, "the name adds no line")
    }

    func testATokenSourceKeepsTodaysOrder() throws {
        let harness = try approved()
        harness.isTerminal = false
        let token = try RelayPairingFixtures.pairing(.enrolmentToken)
        harness.variables = [RelayCommand.tokenVariable: token]
        _ = try harness.perform(try harness.action(caFile: "/tmp/ca.pem"))
        XCTAssertEqual(harness.relay.presentedTokens, [Array(token.utf8)])
        XCTAssertTrue(harness.exchangesOpened.values.isEmpty, "a token never pairs")
        XCTAssertTrue(harness.prompts.values.isEmpty)
        XCTAssertTrue(harness.transcript.shown.isEmpty)
        XCTAssertEqual(harness.dialersMade.values, ["/tmp/ca.pem"])

        let empty = try approved()
        empty.variables = [RelayCommand.tokenVariable: ""]
        _ = failure(empty)
        XCTAssertTrue(empty.dialersMade.values.isEmpty, "the token is read before the dialer is made")
    }

    func testTheCAFileGoesToThePairingAndToTheTunnel() throws {
        let harness = try approved()
        _ = try harness.perform(try harness.action(caFile: "/tmp/ca.pem"))
        XCTAssertEqual(harness.exchangesOpened.values, ["/tmp/ca.pem"])
        XCTAssertEqual(harness.dialersMade.values, ["/tmp/ca.pem"])
        XCTAssertEqual(try RelayEnrolmentStore.load(from: directory)?.trustedCAFile, "/tmp/ca.pem")
    }

    func testAnEnrolmentTheRelayRefusesAfterAPairingSaysWhereToLook() throws {
        let harness = harness([try PairingAnswers.fixtureGrant(), try PairingAnswers.fixtureApproval()])
        let failed = failure(harness)
        XCTAssertEqual(failed as? RelayCommand.Failure, .enrolmentRefusedAfterPairing)
        XCTAssertEqual(failed?.localizedDescription, "The relay refused the enrolment and does not say why. "
            + "Check your devices on the relay's site, then run the command again.")
        XCTAssertNil(try RelayEnrolmentStore.load(from: directory))
    }

    func testOnlyAnAbsentVariableMeansPairing() {
        var environment = RelayCommand.Environment()
        environment.variables = [:]
        XCTAssertTrue(RelayCommand.isPairing(.environment, environment: environment))
        XCTAssertTrue(RelayCommand.isPairing(.pairing, environment: environment))
        XCTAssertFalse(RelayCommand.isPairing(.standardInput, environment: environment))
        XCTAssertFalse(RelayCommand.isPairing(.argument(""), environment: environment))
        environment.variables = [RelayCommand.tokenVariable: ""]
        XCTAssertFalse(RelayCommand.isPairing(.environment, environment: environment))
        XCTAssertTrue(RelayCommand.usage.contains("by pairing with your account"))
    }
}
