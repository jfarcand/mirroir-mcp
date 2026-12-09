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
// ABOUTME: Marked values through every path of a pairing: the device code, the token and any text of an answer reach no output.
// ABOUTME: Outputs are the log, the terminal, the prompt, every error and every file; the search knows four encodings and is itself tested.

import Foundation
import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class RelayPairingSecrecyTests: XCTestCase {

    private static let accountName = "Marked-Account-7731"
    private static let markedError = "MARKED-ERROR-4471"
    private static let markedDescription = "MARKED-DESCRIPTION-5582"
    private static let markedRetryAfter = "MARKED-RETRY-6693"
    private static let markedBody = "MARKED-BODY-7704"
    private static let markedHost = "marked-host-8815.example"
    private static let wireMarkers = [markedError, markedDescription, markedRetryAfter, markedBody, markedHost]

    private var directory = ""

    override func setUp() {
        directory = NSTemporaryDirectory() + "relay-pairing-secrecy-\(UUID().uuidString)"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: directory)
    }

    /// One run of the command: what the relay answers, and what the person types.
    private struct Path {
        let name: String
        let answers: [RelayPairingExchangeResult]
        var answer: String? = "yes"
        var relayTakesTheToken = true
    }

    private func paths() throws -> [Path] {
        let grant = try PairingAnswers.fixtureGrant()
        let approval = try PairingAnswers.fixtureApproval(name: Self.accountName)
        let markedJSON = PairingAnswers.json(["error": Self.markedError, "error_description": Self.markedDescription])
        let described = PairingAnswers.json(["error": "rate_limited", "error_description": Self.markedDescription])
        let markedRefusal = PairingAnswers.reply(429, retryAfter: Self.markedRetryAfter, body: markedJSON)
        let unavailable = PairingAnswers.reply(503, retryAfter: "7", body: described)
        let badURI = PairingAnswers.grantBody(
            deviceCode: try RelayPairingFixtures.pairing(.deviceCode), userCode: try RelayPairingFixtures.pairing(.userCode),
            uri: "https://\(Self.markedHost)/pair")
        return [
            Path(name: "yes", answers: [grant, PairingAnswers.pending, PairingAnswers.slowDown, approval]),
            Path(name: "no", answers: [grant, approval], answer: "no"),
            Path(name: "no answer", answers: [grant, approval], answer: nil),
            Path(name: "enrolment refused", answers: [grant, approval], relayTakesTheToken: false),
            Path(name: "poll stopped by 500", answers: [grant, PairingAnswers.reply(500, body: Self.markedBody)]),
            Path(name: "poll stopped by 400", answers: [grant, PairingAnswers.reply(400, body: markedJSON)]),
            Path(name: "poll stopped by 403", answers: [grant, PairingAnswers.reply(403, retryAfter: Self.markedRetryAfter,
                                                                                 body: markedJSON)]),
            Path(name: "poll denied", answers: [grant, PairingAnswers.reply(400, body: #"{"error":"access_denied"}"#)]),
            Path(name: "poll refused twice", answers: [grant, markedRefusal, unavailable, approval]),
            Path(name: "poll refused past the lifetime",
                 answers: [grant, PairingAnswers.reply(429, retryAfter: "86400", body: markedJSON)]),
            Path(name: "poll without an answer", answers: [grant, .failed("offline"), approval]),
            Path(name: "poll certificate", answers: [grant, .certificateInvalid("the certificate has expired")]),
            Path(name: "unreadable approval", answers: [grant, PairingAnswers.reply(200, body: Self.markedBody)]),
            Path(name: "another host", answers: [grant, try PairingAnswers.fixtureApproval(name: Self.accountName,
                                                                                         host: Self.markedHost)]),
            Path(name: "start refused", answers: [markedRefusal, unavailable, grant, approval]),
            Path(name: "start refused past ten minutes",
                 answers: [PairingAnswers.reply(503, retryAfter: "999999", body: markedJSON)]),
            Path(name: "start stopped", answers: [PairingAnswers.reply(400, retryAfter: Self.markedRetryAfter,
                                                                       body: markedJSON)]),
            Path(name: "start 404", answers: [PairingAnswers.reply(404, body: Self.markedBody)]),
            Path(name: "start unreadable", answers: [PairingAnswers.reply(200, body: Self.markedBody)]),
            Path(name: "start without an answer", answers: [.failed("offline")]),
            Path(name: "start certificate", answers: [.certificateInvalid("the certificate has expired")]),
            Path(name: "refused address", answers: [PairingAnswers.reply(200, body: badURI)]),
        ]
    }

    /// Everything one run wrote anywhere a person or another program can read it.
    private struct Outputs {
        var instructions: [String] = []
        var prompts: [String] = []
        /// Every other output, each with where it came from.
        var others: [(source: String, text: String)] = []

        var all: [(source: String, text: String)] {
            instructions.map { ("the instructions", $0) } + prompts.map { ("the prompt", $0) } + others
        }
    }

    private func files(under root: String) -> [(source: String, text: String)] {
        guard let walker = FileManager.default.enumerator(atPath: root) else { return [] }
        return walker.compactMap { $0 as? String }.compactMap { path in
            FileManager.default.contents(atPath: root + "/" + path).map {
                ("the file \(path)", String(decoding: $0, as: UTF8.self))
            }
        }
    }

    private func run(_ path: Path) throws -> Outputs {
        try? FileManager.default.removeItem(atPath: directory)
        let harness = PairingCommandHarness(directory: directory, answers: path.answers)
        harness.answer = path.answer
        // The production log writer too, so the log file itself is among the outputs.
        harness.alsoLog = { DebugLog.record(RelayCommand.commandName, $0) }
        let token = try RelayPairingFixtures.pairing(.enrolmentToken)
        if path.relayTakesTheToken { harness.relay.allow(token: Array(token.utf8)) }
        var outputs = Outputs()
        do {
            outputs.others.append(("what the command returns", try harness.perform()))
            if path.name == "yes" {
                XCTAssertEqual(harness.relay.presentedTokens, [Array(token.utf8)],
                               "the token must reach the relay: no path may pass by losing it")
            }
        } catch {
            outputs.others.append(("the error's description", error.localizedDescription))
            outputs.others.append(("the error described", String(describing: error)))
            outputs.others.append(("the error reflected", String(reflecting: error)))
            var dumped = ""
            dump(error, to: &dumped)
            outputs.others.append(("the error dumped", dumped))
        }
        XCTAssertEqual(harness.exchange.unusedAnswers, 0, "\(path.name): the path did not run to its end")
        for shown in harness.transcript.shown {
            if shown.hasPrefix("Pair this Mac") { outputs.instructions.append(shown) } else {
                outputs.others.append(("a line shown", shown))
            }
        }
        outputs.prompts = harness.prompts.values
        outputs.others += harness.transcript.logged.map { ("a log line", $0) }
        outputs.others += files(under: directory)
        outputs.others += files(under: PermissionPolicy.globalConfigDir)
        return outputs
    }

    func testNoMarkedValueReachesAnyOutput() throws {
        let deviceCode = try RelayPairingFixtures.pairing(.deviceCode)
        let token = try RelayPairingFixtures.pairing(.enrolmentToken)
        let userCode = try RelayPairingFixtures.pairing(.userCode)
        var sawInstructions = false
        var sawPrompt = false
        var sawLogFile = false
        for path in try paths() {
            let outputs = try run(path)
            for (source, text) in outputs.all {
                for secret in [deviceCode, token] + Self.wireMarkers {
                    XCTAssertEqual(SecretSearch.leaks(of: secret, in: text), [],
                                   "\(path.name): \(source) holds a marked value")
                }
            }
            for (source, text) in outputs.prompts.map({ ("the prompt", $0) }) + outputs.others {
                XCTAssertEqual(SecretSearch.leaks(of: userCode, in: text), [],
                               "\(path.name): \(source) holds the user code")
            }
            for (source, text) in outputs.instructions.map({ ("the instructions", $0) }) + outputs.others {
                XCTAssertEqual(SecretSearch.leaks(of: Self.accountName, in: text), [],
                               "\(path.name): \(source) holds the account name")
            }
            sawInstructions = sawInstructions || outputs.instructions.contains { $0.contains(userCode) }
            sawPrompt = sawPrompt || outputs.prompts.contains { $0.contains(Self.accountName) }
            sawLogFile = sawLogFile || outputs.others.contains { $0.source == "the file debug.log" && !$0.text.isEmpty }
        }
        XCTAssertTrue(sawInstructions, "the user code is shown once, in the instructions")
        XCTAssertTrue(sawPrompt, "the account name is shown once, in the prompt")
        XCTAssertTrue(sawLogFile, "the log file was among the outputs searched")
    }

    func testNoValueOfAPairingHoldsTheDeviceCodeOrTheToken() throws {
        let deviceCode = try RelayPairingFixtures.pairing(.deviceCode)
        let token = try RelayPairingFixtures.pairing(.enrolmentToken)
        let grant = try PairingAnswers.grant()
        let session = RelayPairingSession(grant: grant, dialledHost: TestRelay.hostname, startedAt: 0)
        var values: [Any] = [grant, session, session.begin()]
        let answers = [
            PairingAnswers.pending, PairingAnswers.slowDown, .failed("offline"),
            PairingAnswers.reply(429, retryAfter: "30", body: #"{"error":"rate_limited"}"#),
            PairingAnswers.reply(503, retryAfter: "86400"), try PairingAnswers.fixtureApproval(),
        ]
        for (index, answer) in answers.enumerated() {
            let answered = session.record(answer, now: TimeInterval(index + 1))
            values.append(answered.step)
            values.append(answered.event)
            if case .finished(let outcome) = answered.step {
                values.append(outcome)
                values.append(RelayPairer.Failure.ended(outcome, host: TestRelay.hostname))
                if case .approved(let approval) = outcome {
                    values.append(approval)
                    XCTAssertEqual(approval.enrolmentToken.reveal(), Array(token.utf8))
                }
            }
        }
        XCTAssertTrue(values.contains { $0 is RelayPairingApproval }, "the approval was among the values searched")
        for value in values {
            var dumped = ""
            dump(value, to: &dumped)
            for text in [dumped, String(reflecting: value), String(describing: value)] {
                for secret in [deviceCode, token] {
                    XCTAssertEqual(SecretSearch.leaks(of: secret, in: text), [], "\(type(of: value)): \(text)")
                }
            }
        }
    }

    func testTheSearchFindsALeakInEachEncoding() throws {
        let secret = try RelayPairingFixtures.pairing(.deviceCode)
        let bytes = Array(secret.utf8)
        var dumped = ""
        dump(bytes, to: &dumped)
        let planted: [(form: String, text: String)] = [
            ("text", "device code \(secret) received"),
            ("decimal bytes", "bytes: \(bytes)"),
            ("decimal bytes", dumped),
            ("decimal bytes", String(reflecting: Data(bytes) as NSData as AnyObject) + " \(bytes.map(String.init).joined(separator: " "))"),
            ("hexadecimal", "<" + bytes.map { String(format: "%02X", $0) }.joined() + ">"),
            ("hexadecimal", bytes.map { String(format: "%02x", $0) }.joined()),
            ("base64", "data=\(Data(bytes).base64EncodedString())"),
        ]
        for (form, text) in planted {
            XCTAssertTrue(SecretSearch.leaks(of: secret, in: text).contains(form), "a leak as \(form) is not found")
        }
        XCTAssertEqual(Set(planted.map(\.form)), Set(SecretSearch.formNames), "every form has a planted leak")
        XCTAssertEqual(SecretSearch.leaks(of: secret, in: "pairing poll: HTTP 400, code authorization_pending"), [])
        XCTAssertEqual(SecretSearch.leaks(of: secret, in: String(describing: RelaySecret(secret))), [])
    }
}
