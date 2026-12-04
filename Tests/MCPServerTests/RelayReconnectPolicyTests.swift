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
// ABOUTME: The relay tunnel's reconnect table and backoff schedule, and the order of attempts of an enrolment.
// ABOUTME: Pure functions with an injected random draw, so the whole schedule is checked without waiting.

import XCTest
@testable import mirroir_mcp

final class RelayReconnectPolicyTests: XCTestCase {

    private func decide(_ end: RelayTunnelEnd, readyFor: TimeInterval? = nil,
                        backoff: inout RelayReconnectPolicy.Backoff,
                        random: (ClosedRange<TimeInterval>) -> TimeInterval = { $0.upperBound })
        -> RelayReconnectPolicy.Decision {
        RelayReconnectPolicy.decide(after: end, readyFor: readyFor, backoff: &backoff, random: random)
    }

    private func relay(_ code: RelayErrorCode) -> RelayTunnelEnd { .relayGoaway(code: code.rawValue) }

    func testTheBackoffDoublesFromOneSecondToSixtyAndDrawsFromTheUpperHalf() {
        var backoff = RelayReconnectPolicy.Backoff()
        var ranges: [ClosedRange<TimeInterval>] = []
        for _ in 0..<9 {
            _ = decide(.transport(.lost), backoff: &backoff) { range in
                ranges.append(range)
                return range.lowerBound
            }
        }
        XCTAssertEqual(ranges, [0.5...1, 1...2, 2...4, 4...8, 8...16, 16...32, 30...60, 30...60, 30...60])
        XCTAssertEqual(backoff.attempt, 9)
        XCTAssertEqual(RelayReconnectPolicy.ceiling(attempt: 10_000), 60, "a long outage does not overflow")
    }

    func testTheDelayIsTheRandomDraw() {
        var backoff = RelayReconnectPolicy.Backoff(attempt: 3)
        XCTAssertEqual(decide(.transport(.lost), backoff: &backoff) { _ in 5.5 }, .reconnect(after: 5.5))
    }

    func testSixtySecondsInReadyStartTheCountOver() {
        var backoff = RelayReconnectPolicy.Backoff(attempt: 5)
        XCTAssertEqual(decide(.transport(.lost), readyFor: 59.9, backoff: &backoff), .reconnect(after: 32))
        XCTAssertEqual(backoff.attempt, 6)
        XCTAssertEqual(decide(.transport(.lost), readyFor: 60, backoff: &backoff), .reconnect(after: 1))
        XCTAssertEqual(backoff.attempt, 1)
    }

    func testAPlannedShutdownReconnectsWithinOneSecondWithoutCountingAFailure() {
        var backoff = RelayReconnectPolicy.Backoff()
        var range: ClosedRange<TimeInterval>?
        let decision = decide(relay(.noError), backoff: &backoff) { range = $0; return 0.25 }
        XCTAssertEqual(decision, .reconnect(after: 0.25))
        XCTAssertEqual(range, 0...1)
        XCTAssertEqual(backoff.attempt, 0)
        XCTAssertEqual(decide(.transport(.connectFailed("refused")), backoff: &backoff), .reconnect(after: 1),
                       "if that attempt fails, back off")
    }

    func testRateLimitingStartsFromTheLongestDelay() {
        for end in [relay(.rateLimited), .transport(.httpStatus(429))] {
            var backoff = RelayReconnectPolicy.Backoff()
            var range: ClosedRange<TimeInterval>?
            _ = decide(end, backoff: &backoff) { range = $0; return $0.lowerBound }
            XCTAssertEqual(range, 30...60, "\(end)")
        }
    }

    func testCausesThatBackOff() {
        let codes: [RelayErrorCode] = [.idleTimeout, .handshakeTimeout, .internalError, .protocolError,
                                       .frameTooLarge, .flowControlError]
        var ends = codes.map(relay) + codes.map(RelayTunnelEnd.localGoaway)
        ends += [.relayGoaway(code: 0xbeef), .transport(.lost), .transport(.connectFailed("dns")),
                 .transport(.httpStatus(503)), .transport(.subprotocolMissing)]
        for end in ends {
            var backoff = RelayReconnectPolicy.Backoff()
            XCTAssertEqual(decide(end, backoff: &backoff), .reconnect(after: 1), "\(end)")
            XCTAssertEqual(backoff.attempt, 1, "\(end)")
        }
    }

    func testCausesThatStopUntilTheOperatorActs() {
        let stops: [(RelayTunnelEnd, RelayReconnectPolicy.StopReason)] = [
            (relay(.authFailed), .authFailed), (relay(.deviceRevoked), .deviceRevoked),
            (relay(.enrolmentRejected), .enrolmentRejected), (relay(.replaced), .replaced),
            (relay(.unsupportedVersion), .unsupportedVersion), (.localGoaway(.unsupportedVersion), .unsupportedVersion),
            (.keyFailed, .keyFailed), (.localGoaway(.noError), .shutdown),
        ]
        for (end, reason) in stops {
            var backoff = RelayReconnectPolicy.Backoff()
            XCTAssertEqual(decide(end, backoff: &backoff), .stop(reason), "\(end)")
            XCTAssertEqual(backoff.attempt, 0, "\(end)")
            XCTAssertFalse(reason.explanation.isEmpty)
        }
    }

    func testACertificateThatDoesNotValidateWaitsInItsOwnClassWithoutDoubling() {
        XCTAssertEqual(RelayReconnectPolicy.certificateBackOffMaxDelay, 300)
        XCTAssertEqual(RelayReconnectPolicy.certificateBackOffDelays, 150...300)
        var backoff = RelayReconnectPolicy.Backoff(attempt: 4)
        var ranges: [ClosedRange<TimeInterval>] = []
        for attempt in 0..<12 {
            let decision = decide(.transport(.certificateInvalid("expired")), backoff: &backoff) { range in
                ranges.append(range)
                return 200 + TimeInterval(attempt)
            }
            XCTAssertEqual(decision, .certificateBackOff(after: 200 + TimeInterval(attempt), detail: "expired"))
        }
        XCTAssertEqual(ranges, Array(repeating: 150...300, count: 12), "the same range at every attempt, without end")
        XCTAssertEqual(backoff.attempt, 4, "the count of failed attempts belongs to the other causes")
    }

    // MARK: - Enrolment

    private let ready = RelayTunnelFrame.Ready(deviceHostname: "abc.relay.example", maxStreams: 1,
                                               initialWindow: 16_384, pingIntervalSecs: 5, idleTimeoutSecs: 6)

    func testReadyEndsAnEnrolmentAtEveryStep() {
        for step in [RelayEnrolmentPlan.Step.enrol, .attachAfterLostReady, .attachAfterRejection] {
            XCTAssertEqual(RelayEnrolmentPlan.next(after: step, outcome: .ready(ready)), .enrolled(ready))
        }
    }

    func testAnEnrolThatEndsAfterAuthIsFollowedByAnAttach() {
        XCTAssertEqual(RelayEnrolmentPlan.next(after: .enrol, outcome: .ended(.transport(.lost), authSent: true)),
                       .attempt(.attachAfterLostReady))
        XCTAssertEqual(RelayEnrolmentPlan.next(after: .enrol,
                                               outcome: .ended(.localGoaway(.handshakeTimeout), authSent: true)),
                       .attempt(.attachAfterLostReady))
        // The attach says the key is unknown: the enrolment had not happened, so the same token is tried again.
        XCTAssertEqual(RelayEnrolmentPlan.next(after: .attachAfterLostReady,
                                               outcome: .ended(relay(.authFailed), authSent: true)),
                       .attempt(.enrol))
    }

    func testAnEnrolThatEndsBeforeAuthIsTriedAgain() {
        let end = RelayTunnelEnd.transport(.connectFailed("refused"))
        XCTAssertEqual(RelayEnrolmentPlan.next(after: .enrol, outcome: .ended(end, authSent: false)),
                       .retry(.enrol, end))
    }

    func testARefusedEnrolmentGetsOneAttachBeforeGivingUp() {
        XCTAssertEqual(RelayEnrolmentPlan.next(after: .enrol,
                                               outcome: .ended(relay(.enrolmentRejected), authSent: true)),
                       .attempt(.attachAfterRejection))
        XCTAssertEqual(RelayEnrolmentPlan.next(after: .attachAfterRejection,
                                               outcome: .ended(relay(.authFailed), authSent: true)),
                       .tokenRefused)
    }

    func testAnAnswerFromTheRelayIsNotALostReady() {
        // The relay answered AUTH with a refusal, so it enrolled nothing.
        XCTAssertEqual(RelayEnrolmentPlan.next(after: .enrol, outcome: .ended(relay(.authFailed), authSent: true)),
                       .retry(.enrol, relay(.authFailed)))
        XCTAssertEqual(RelayEnrolmentPlan.next(after: .attachAfterRejection,
                                               outcome: .ended(.transport(.lost), authSent: false)),
                       .retry(.attachAfterRejection, .transport(.lost)))
    }
}
