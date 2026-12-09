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
// ABOUTME: One pairing's state machine: the interval, slow_down, refusals, connection failures, every answer that ends it, and its lifetime.
// ABOUTME: The session reads no clock, so each test gives it the time an answer arrived and reads the step it returns.

import Foundation
import XCTest
@testable import mirroir_mcp

final class RelayPairingSessionTests: XCTestCase {

    private func session(interval: Int? = 5, expiresIn: Int = 600) throws -> RelayPairingSession {
        RelayPairingSession(grant: try PairingAnswers.grant(interval: interval, expiresIn: expiresIn),
                            dialledHost: TestRelay.hostname, startedAt: 0)
    }

    private func error(_ status: Int, _ code: String?) -> RelayPairingExchangeResult {
        PairingAnswers.reply(status, body: code.map { #"{"error":"\#($0)"}"# } ?? "")
    }

    func testItPollsAtTheIntervalItWasGiven() throws {
        let five = try session()
        XCTAssertEqual(five.begin(), .poll(after: 5))
        let answered = five.record(PairingAnswers.reply(400, body: #"{"error":"authorization_pending"}"#, reused: true),
                                   now: 5)
        XCTAssertEqual(answered.step, .poll(after: 5))
        XCTAssertEqual(answered.event, .pending(reusedConnection: true))
        XCTAssertEqual(try session(interval: 20).begin(), .poll(after: 20))
        XCTAssertEqual(try session(interval: nil).begin(), .poll(after: 5))
    }

    func testSlowDownAddsFiveSecondsForGoodUpToSixty() throws {
        let session = try session()
        var now: TimeInterval = 1
        for expected in stride(from: 10, through: 60, by: 5) {
            let answered = session.record(PairingAnswers.slowDown, now: now)
            XCTAssertEqual(answered.event, .slowDown(interval: expected))
            XCTAssertEqual(answered.step, .poll(after: TimeInterval(expected)))
            now += 1
        }
        XCTAssertEqual(session.record(PairingAnswers.slowDown, now: now).event, .slowDown(interval: 60))
        XCTAssertEqual(session.record(PairingAnswers.pending, now: now).step, .poll(after: 60), "the interval stays")
    }

    func testARefusalWaitsOnceAndLeavesTheIntervalAlone() throws {
        let session = try session()
        let refused = session.record(PairingAnswers.reply(429, retryAfter: "45", body: #"{"error":"rate_limited"}"#),
                                     now: 10)
        XCTAssertEqual(refused.step, .poll(after: 45))
        XCTAssertEqual(refused.event, .refused(status: 429, retryAfter: .seconds(45), code: .rateLimited, wait: 45,
                                               codeStillGood: true))
        XCTAssertEqual(session.interval, 5)
        XCTAssertEqual(session.record(PairingAnswers.pending, now: 55).step, .poll(after: 5),
                       "the wait was for that one poll")
        let unavailable = session.record(PairingAnswers.reply(503), now: 60)
        XCTAssertEqual(unavailable.event, .refused(status: 503, retryAfter: .none, code: .none, wait: 10,
                                                   codeStillGood: true))
    }

    func testAConnectionFailureWaitsTwiceTheInterval() throws {
        let session = try session()
        _ = session.record(PairingAnswers.slowDown, now: 1)
        let failed = session.record(.failed("the network is down"), now: 2)
        XCTAssertEqual(failed.step, .poll(after: 20))
        XCTAssertEqual(failed.event, .unreachable(wait: 20, codeStillGood: true))
        XCTAssertEqual(session.interval, 10)
    }

    func testAccessDeniedExpiredTokenAndInvalidGrantEndIt() throws {
        let ends: [(String, RelayPairingSession.Outcome)] = [
            ("access_denied", .denied), ("expired_token", .expired), ("invalid_grant", .unknownPairing),
        ]
        for (code, outcome) in ends {
            let session = try session()
            let answered = session.record(error(400, code), now: 5)
            XCTAssertEqual(answered.step, .finished(outcome), code)
            XCTAssertEqual(answered.event, .ended(outcome), code)
            XCTAssertNil(session.tokenRequest(), "\(code): nothing is polled after the end")
        }
    }

    func testAPollAnswered403Or404Or500EndsThePairing() throws {
        for status in [403, 404, 500, 302, 201, 204] {
            for code in [nil, "authorization_pending", "slow_down", "rate_limited"] as [String?] {
                let session = try session()
                let answered = session.record(error(status, code), now: 5)
                guard case .finished(.stopped(let stopped, _)) = answered.step else {
                    XCTFail("HTTP \(status) with \(code ?? "no code") did not end the pairing: \(answered.step)")
                    continue
                }
                XCTAssertEqual(stopped, status)
            }
        }
    }

    func testA400WithNoCodeEndsThePairing() throws {
        let bodies: [(String, RelayPairingErrorCode)] = [
            ("", .none), ("{}", .none), ("<html>", .none), (#"{"error":"brand_new"}"#, .other),
            (#"{"error":"invalid_request"}"#, .invalidRequest), (#"{"error":"invalid_client"}"#, .invalidClient),
            (#"{"error":"unsupported_grant_type"}"#, .unsupportedGrantType),
            (#"{"error":"rate_limited"}"#, .rateLimited),
        ]
        for (body, code) in bodies {
            let session = try session()
            XCTAssertEqual(session.record(PairingAnswers.reply(400, body: body), now: 5).step,
                           .finished(.stopped(status: 400, code: code)), body)
        }
    }

    func testARuleRefusalWithInvalidRequestStopsByItsStatus() throws {
        for status in [401, 403, 405, 413, 415, 421, 431] {
            let session = try session()
            XCTAssertEqual(session.record(error(status, "invalid_request"), now: 5).step,
                           .finished(.stopped(status: status, code: .invalidRequest)), "HTTP \(status)")
        }
    }

    func testAnApprovalEndsItAndABadOneIsNoApproval() throws {
        let approved = try session().record(try PairingAnswers.fixtureApproval(), now: 5)
        guard case .finished(.approved(let approval)) = approved.step else { return XCTFail("\(approved.step)") }
        XCTAssertEqual(approval.accountName, "octocat")
        XCTAssertEqual(try session().record(PairingAnswers.reply(200, body: "{}"), now: 5).step,
                       .finished(.unreadableApproval))
        XCTAssertEqual(try session().record(try PairingAnswers.fixtureApproval(host: "evil.example"), now: 5).step,
                       .finished(.relayNamedAnotherHost))
    }

    func testItStopsAtSixHundredSecondsWhateverItWasTold() throws {
        let session = try session(expiresIn: 86_400)
        XCTAssertEqual(session.record(PairingAnswers.pending, now: 594).step, .poll(after: 5))
        XCTAssertEqual(session.record(PairingAnswers.pending, now: 595).step, .expire(after: 5),
                       "no request is sent at the deadline")
        XCTAssertEqual(session.record(PairingAnswers.pending, now: 599.5).step, .expire(after: 0.5))
        XCTAssertEqual(session.record(PairingAnswers.pending, now: 700).step, .expire(after: 0))
        let short = try self.session(expiresIn: 12)
        XCTAssertEqual(short.begin(), .poll(after: 5))
        XCTAssertEqual(short.record(PairingAnswers.pending, now: 5).step, .poll(after: 5))
        XCTAssertEqual(short.record(PairingAnswers.pending, now: 10).step, .expire(after: 2))
        XCTAssertEqual(try self.session(interval: 30, expiresIn: 20).begin(), .expire(after: 20))
        let failed = short.record(.failed("down"), now: 11)
        XCTAssertEqual(failed.event, .unreachable(wait: 10, codeStillGood: false))
    }

    func testACertificateFailureEndsItAtOnce() throws {
        let session = try session()
        XCTAssertEqual(session.record(.certificateInvalid("expired"), now: 5).step,
                       .finished(.certificateInvalid("expired")))
        XCTAssertNil(session.tokenRequest())
    }

    func testClosingLetsGoOfTheDeviceCode() throws {
        let session = try session()
        XCTAssertNotNil(session.tokenRequest())
        session.close()
        XCTAssertNil(session.tokenRequest())
    }
}
