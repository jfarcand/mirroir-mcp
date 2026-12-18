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
// ABOUTME: The pairing vectors for a connector, member by member and case by case: the two request bodies, the fingerprint and the 14 refused answers.
// ABOUTME: Every value comes from Tests/Fixtures/relay-pairing; a case is named by its `name` in every failure.

import Foundation
import XCTest
@testable import mirroir_mcp

final class RelayPairingFixtureTests: XCTestCase {

    private typealias Fixtures = RelayPairingFixtures

    func testEveryMemberOfTheFixtureIsReadByATest() throws {
        let members = Set(try Fixtures.pairingObject().keys)
        XCTAssertEqual(members.subtracting(Fixtures.prose), Set(Fixtures.Member.allCases.map(\.rawValue)),
                       "pairing.json and the members the tests read must be the same set")
        XCTAssertTrue(Fixtures.prose.isSubset(of: members))
    }

    func testTheDeviceAuthorizationBodyIsTheFixtures() throws {
        let body = RelayPairingRequest.deviceAuthorization(publicKey: try Fixtures.publicKey(),
                                                           deviceName: try Fixtures.pairing(.deviceName))
        XCTAssertEqual(String(decoding: body, as: UTF8.self), try Fixtures.pairing(.deviceAuthorizationBody))
        XCTAssertEqual(RelayPairingRequest.deviceName(from: try Fixtures.pairing(.deviceName)),
                       try Fixtures.pairing(.deviceName), "a name that is printable ASCII is sent as it is")
    }

    func testTheKeyParameterThumbprintAndFingerprintAreTheFixtures() throws {
        let key = try Fixtures.publicKey()
        XCTAssertEqual(OAuthSecret.base64URL(key), try Fixtures.pairing(.devicePublicKeyParam))
        let thumbprint = try XCTUnwrap(RelayTunnelSignature.thumbprint(publicKey: key))
        XCTAssertEqual(RelayFixtures.hex(thumbprint), try Fixtures.pairing(.thumbprint))
        XCTAssertEqual(RelayTunnelSignature.fingerprint(publicKey: key), try Fixtures.pairing(.fingerprint))
        XCTAssertNil(RelayTunnelSignature.fingerprint(publicKey: Array(key.dropLast())))
    }

    func testTheTokenRequestBodyIsTheFixtures() throws {
        let body = RelayPairingRequest.token(deviceCode: RelaySecret(try Fixtures.pairing(.deviceCode)))
        XCTAssertEqual(String(decoding: body, as: UTF8.self), try Fixtures.pairing(.tokenBody))
        let session = RelayPairingSession(grant: try PairingAnswers.grant(), dialledHost: TestRelay.hostname,
                                          startedAt: 0)
        XCTAssertEqual(session.tokenRequest().map { String(decoding: $0, as: UTF8.self) },
                       try Fixtures.pairing(.tokenBody))
    }

    func testTheUserCodeIsShownAsTheRelaySentIt() throws {
        let scheduler = SteppingScheduler()
        let exchange = ScriptedPairingExchange(scheduler, [try PairingAnswers.fixtureGrant(),
                                                           try PairingAnswers.fixtureApproval()])
        let transcript = PairingTranscript()
        let directory = NSTemporaryDirectory() + "pairing-fixture-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let approval = try RelayPairer.pair(
            endpoint: try RelayEndpoint("https://\(TestRelay.hostname)"),
            key: PublicOnlyDeviceKey(publicKey: try Fixtures.publicKey()),
            deviceName: try Fixtures.pairing(.deviceName),
            dependencies: .init(exchange: exchange, scheduler: scheduler, now: { Date() }, directory: directory,
                                progress: transcript.progress, log: transcript.log))
        let instructions = try XCTUnwrap(transcript.shown.first)
        XCTAssertTrue(instructions.contains("Type this code:   \(try Fixtures.pairing(.userCode))\n"), instructions)
        XCTAssertTrue(instructions.contains("fingerprint:   \(try Fixtures.pairing(.fingerprint))\n"), instructions)
        XCTAssertTrue(instructions.contains("Open   \(PairingAnswers.verificationURI)   and sign in."), instructions)
        XCTAssertEqual(exchange.posts.map(\.path), [.deviceAuthorization, .token])
        XCTAssertEqual(exchange.posts.map { String(decoding: $0.form, as: UTF8.self) },
                       [try Fixtures.pairing(.deviceAuthorizationBody), try Fixtures.pairing(.tokenBody)])
        XCTAssertEqual(approval.enrolmentToken.reveal(), Array(try Fixtures.pairing(.enrolmentToken).utf8))
    }

    func testTheTwoRefusalBodiesAreReadAsTheirCodes() throws {
        XCTAssertEqual(RelayPairingResponse.errorCode(body: Data(try Fixtures.pairing(.rateLimitedBody).utf8)),
                       .rateLimited)
        XCTAssertEqual(RelayPairingResponse.errorCode(body: Data(try Fixtures.pairing(.unavailableBody).utf8)),
                       .temporarilyUnavailable)
    }
}

/// The 14 answers with 429 or 503 of `refused-requests.json`.
final class RelayPairingWaitFixtureTests: XCTestCase {

    private static let caseCount = 14
    private static let lifetime = 600
    /// What the log says of each case's Retry-After and code, written here from the rule.
    private static let logged: [String: (retryAfter: String, code: String)] = [
        "retry-after-above-twice-interval": ("60 s", "rate_limited"),
        "retry-after-below-twice-interval": ("1 s", "rate_limited"),
        "interval-10-after-slow-down": ("8 s", "rate_limited"),
        "503-with-retry-after": ("8 s", "temporarily_unavailable"),
        "503-no-retry-after": ("none", "temporarily_unavailable"),
        "429-empty-body": ("30 s", "none"),
        "429-body-not-json": ("30 s", "none"),
        "429-body-access-denied": ("30 s", "access_denied"),
        "retry-after-http-date": ("not delay-seconds (counted as 0)", "rate_limited"),
        "retry-after-fraction": ("not delay-seconds (counted as 0)", "rate_limited"),
        "retry-after-minus-sign": ("not delay-seconds (counted as 0)", "rate_limited"),
        "retry-after-plus-sign": ("not delay-seconds (counted as 0)", "rate_limited"),
        "retry-after-above-600": ("above 600 s (counted as 600)", "rate_limited"),
        "retry-after-30-digits": ("above 600 s (counted as 600)", "rate_limited"),
    ]

    private func cases() throws -> [RelayPairingFixtures.RefusedCase] {
        let cases = try RelayPairingFixtures.refusedCases()
        XCTAssertEqual(cases.count, Self.caseCount)
        XCTAssertEqual(Set(cases.map(\.name)).count, cases.count, "every case has its own name")
        return cases
    }

    /// A session whose interval is the case's: each `slow_down` adds 5 seconds to the 5 it starts with.
    private func session(at interval: Int, name: String) throws -> (RelayPairingSession, now: TimeInterval) {
        let session = RelayPairingSession(grant: try PairingAnswers.grant(), dialledHost: TestRelay.hostname,
                                          startedAt: 0)
        var now: TimeInterval = 1
        while session.interval < interval {
            _ = session.record(PairingAnswers.slowDown, now: now)
            now += 1
        }
        XCTAssertEqual(session.interval, interval, name)
        return (session, now)
    }

    func testEveryCaseGivesItsWait() throws {
        for item in try cases() {
            XCTAssertEqual(RelayPairingResponse.kind(status: item.status), .refused, item.name)
            XCTAssertEqual(RelayPairingWait.afterRefusal(RelayPairingWait.read(item.retryAfter), interval: item.interval),
                           item.wait, item.name)
        }
    }

    func testEveryCaseGivesItsWaitInASession() throws {
        for item in try cases() {
            let (session, now) = try session(at: item.interval, name: item.name)
            guard case .refused(let status, _, _, let wait, _) = session.record(item.reply, now: now).event else {
                XCTFail("\(item.name): the answer is not read as a refusal")
                continue
            }
            XCTAssertEqual(status, item.status, item.name)
            XCTAssertEqual(wait, item.wait, item.name)
            XCTAssertEqual(session.interval, item.interval, "\(item.name): a refusal leaves the interval alone")
        }
    }

    func testNoCaseEndsThePairing() throws {
        var outlasting: [String] = []
        for item in try cases() {
            let (session, now) = try session(at: item.interval, name: item.name)
            let answered = session.record(item.reply, now: now)
            guard case .refused(_, _, _, _, let codeStillGood) = answered.event else {
                XCTFail("\(item.name): the answer is not read as a refusal")
                continue
            }
            switch answered.step {
            case .finished(let outcome):
                XCTFail("\(item.name) ended the pairing: \(outcome)")
            case .poll(let after):
                XCTAssertEqual(after, TimeInterval(item.wait), item.name)
                XCTAssertTrue(codeStillGood, item.name)
                let approved = session.record(try PairingAnswers.fixtureApproval(), now: now + after)
                guard case .finished(.approved) = approved.step else {
                    XCTFail("\(item.name): the approval that follows does not complete the pairing")
                    continue
                }
            case .expire(let after):
                // The wait is as long as a pairing lasts: no poll can follow it, in any connector.
                outlasting.append(item.name)
                XCTAssertFalse(codeStillGood, item.name)
                XCTAssertEqual(after, TimeInterval(Self.lifetime) - now, "\(item.name): it ends at the deadline")
                XCTAssertNotNil(session.tokenRequest(), "\(item.name): the answer itself ends nothing")
            }
        }
        XCTAssertEqual(outlasting.sorted(), ["retry-after-30-digits", "retry-after-above-600"])
    }

    func testTheBodyNeverChangesTheWait() throws {
        let bodies: [Data] = [
            Data(), Data(#"{"error":"rate_limited"}"#.utf8), Data(#"{"error":"access_denied"}"#.utf8),
            Data(#"{"error":"expired_token"}"#.utf8), Data(#"{"error":"invalid_grant","retry_after":1}"#.utf8),
            Data("<html>Too Many Requests</html>".utf8), Data([0xff, 0xfe, 0x00, 0xc3, 0x28]),
            Data(repeating: UInt8(ascii: "{"), count: 64 * 1024),
        ]
        for item in try cases() {
            for (index, body) in bodies.enumerated() {
                let (session, now) = try session(at: item.interval, name: item.name)
                let reply = RelayPairingExchangeResult.reply(.init(status: item.status, retryAfter: item.retryAfter,
                                                                   body: body, reusedConnection: false))
                let answered = session.record(reply, now: now)
                guard case .refused(_, _, _, let wait, _) = answered.event else {
                    XCTFail("\(item.name), body \(index): the answer is not read as a refusal")
                    continue
                }
                XCTAssertEqual(wait, item.wait, "\(item.name), body \(index)")
                XCTAssertEqual(session.interval, item.interval, "\(item.name), body \(index)")
                if case .finished = answered.step { XCTFail("\(item.name), body \(index) ended the pairing") }
            }
        }
    }

    func testTheLogNamesStatusRetryAfterAndCodeForEachCase() throws {
        for item in try cases() {
            let expected = try XCTUnwrap(Self.logged[item.name], "no log form is written for \(item.name)")
            let (session, now) = try session(at: item.interval, name: item.name)
            let line = RelayPairingText.log(session.record(item.reply, now: now).event)
            XCTAssertFalse(line.verbose, item.name)
            XCTAssertEqual(line.line, "pairing poll refused: HTTP \(item.status), Retry-After \(expected.retryAfter), "
                + "code \(expected.code); next request in \(item.wait) s", item.name)
        }
    }

    func testTheThirteenCasesAtIntervalFiveHoldForTheStartRequest() throws {
        let atFive = try cases().filter { $0.interval == RelayPairingWait.firstInterval }
        XCTAssertEqual(atFive.count, Self.caseCount - 1)
        var stoppedAtOnce: [String] = []
        for item in atFive {
            let directory = NSTemporaryDirectory() + "pairing-start-\(UUID().uuidString)"
            defer { try? FileManager.default.removeItem(atPath: directory) }
            let scheduler = SteppingScheduler()
            let exchange = ScriptedPairingExchange(scheduler, [item.reply, try PairingAnswers.fixtureGrant(),
                                                               try PairingAnswers.fixtureApproval()])
            let transcript = PairingTranscript()
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let endpoint = try RelayEndpoint("https://\(TestRelay.hostname)")
            let dependencies = RelayPairer.Dependencies(
                exchange: exchange, scheduler: scheduler, now: { now }, directory: directory,
                progress: transcript.progress, log: transcript.log)
            let expected = try XCTUnwrap(Self.logged[item.name])
            do {
                _ = try RelayPairer.pair(endpoint: endpoint, key: PublicOnlyDeviceKey(publicKey: try RelayPairingFixtures.publicKey()),
                                         deviceName: "studio", dependencies: dependencies)
                XCTAssertEqual(scheduler.delays.first, TimeInterval(item.wait), item.name)
                XCTAssertEqual(exchange.posts.map(\.path), [.deviceAuthorization, .deviceAuthorization, .token], item.name)
                XCTAssertEqual(exchange.posts[1].at - exchange.posts[0].at, TimeInterval(item.wait), item.name)
                XCTAssertTrue(transcript.shown[0].contains("There is no code yet. Next try in \(item.wait) s."), item.name)
            } catch RelayPairer.Failure.startOutlasted(let status, let notBefore) {
                stoppedAtOnce.append(item.name)
                XCTAssertEqual(status, item.status, item.name)
                XCTAssertEqual(notBefore, now.addingTimeInterval(TimeInterval(item.wait)), item.name)
                XCTAssertEqual(exchange.posts.count, 1, "\(item.name): nothing is sent again")
                XCTAssertTrue(scheduler.delays.isEmpty, "\(item.name): nothing is waited for")
                XCTAssertEqual(RelayPairingWaitStore.notBefore(for: endpoint.url, in: directory), notBefore, item.name)
            }
            XCTAssertEqual(transcript.logged[1], "pairing start refused: HTTP \(item.status), Retry-After "
                + "\(expected.retryAfter), code \(expected.code); next request in \(item.wait) s", item.name)
        }
        XCTAssertEqual(stoppedAtOnce.sorted(), ["retry-after-30-digits", "retry-after-above-600"])
    }
}
