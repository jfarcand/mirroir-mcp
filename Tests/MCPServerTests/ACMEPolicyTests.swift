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
// ABOUTME: Tests for when an order may go out (backoff, the failed-validation and per-week caps under Let's Encrypt's
// ABOUTME: limits) and when a certificate is renewed (ARI's window, or two thirds of its lifetime).

import XCTest
@testable import mirroir_mcp

final class ACMEPolicyTests: XCTestCase {

    private typealias Policy = ACMEAttemptPolicy
    private let host = "k7q2m4xw3nbv5hty.relay.example"
    private let directory = "https://acme.test/dir"
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    private func attempt(_ outcome: Policy.Attempt.Outcome, ago seconds: TimeInterval,
                         host: String? = nil) -> Policy.Attempt {
        Policy.Attempt(at: now - seconds, hostname: host ?? self.host, directory: directory, outcome: outcome)
    }

    private func earliest(_ history: [Policy.Attempt]) -> Date? {
        Policy.earliestAttempt(history: history, hostname: host, directory: directory, now: now)
    }

    func testNoHistoryOrALastSuccessAllowsAnOrderNow() {
        XCTAssertNil(earliest([]))
        XCTAssertNil(earliest([attempt(.failed, ago: 100), attempt(.issued, ago: 50)]))
    }

    func testEachFailureInARowDoublesTheBackoffUpToADay() {
        XCTAssertEqual(Policy.backoff(afterFailures: 1), 15 * 60)
        XCTAssertEqual(Policy.backoff(afterFailures: 2), 30 * 60)
        XCTAssertEqual(Policy.backoff(afterFailures: 3), 60 * 60)
        XCTAssertEqual(Policy.backoff(afterFailures: 40), Policy.maxBackoff)
        XCTAssertEqual(earliest([attempt(.failed, ago: 60)]), now - 60 + 15 * 60)
        XCTAssertEqual(earliest([attempt(.failed, ago: 3_000), attempt(.failed, ago: 60)]), now - 60 + 30 * 60)
        // A backoff already over allows an order now.
        XCTAssertNil(earliest([attempt(.failed, ago: 16 * 60)]))
    }

    func testFailedValidationsStayUnderTheHourlyLimit() {
        // Three failed validations in the hour hold the next order until the oldest is an hour old,
        // even where the backoff alone would allow it sooner.
        let history = [attempt(.failedValidation, ago: 50 * 60), attempt(.issued, ago: 45 * 60),
                       attempt(.failedValidation, ago: 40 * 60), attempt(.issued, ago: 35 * 60),
                       attempt(.failedValidation, ago: 30 * 60), attempt(.issued, ago: 20 * 60)]
        XCTAssertEqual(earliest(history), now - 50 * 60 + Policy.hour)
        XCTAssertLessThan(Policy.failedValidationsPerHour, 5, "Let's Encrypt allows 5 an hour")
    }

    func testCertificatesStayUnderTheWeeklyLimitForTheName() {
        let day: TimeInterval = 86_400
        let history = (0..<Policy.certificatesPerWeek).map { attempt(.issued, ago: Double(6 - $0) * day) }
        XCTAssertEqual(earliest(history), now - 6 * day + Policy.week)
        XCTAssertLessThan(Policy.certificatesPerWeek, 5, "Let's Encrypt allows 5 a week per exact name set")
        // Another name's certificates do not count.
        let others = (0..<10).map { _ in attempt(.issued, ago: day, host: "other.relay.example") }
        XCTAssertNil(earliest(others))
    }

    func testAnOrderCutShortCountsAgainstEveryLimit() throws {
        // A serve killed mid-order left its attempt `started`: it backs off like a failure.
        XCTAssertEqual(earliest([attempt(.started, ago: 60)]), now - 60 + Policy.firstBackoff)
        // It may have failed a validation: three of them hold at least the hour (here the week
        // holds longer, since each may also have been issued).
        let validations = [attempt(.started, ago: 50 * 60), attempt(.issued, ago: 45 * 60),
                           attempt(.started, ago: 40 * 60), attempt(.issued, ago: 35 * 60),
                           attempt(.started, ago: 30 * 60), attempt(.issued, ago: 20 * 60)]
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(earliest(validations)), now - 50 * 60 + Policy.hour)
        // It may have been issued: it counts toward the week's certificates.
        let day: TimeInterval = 86_400
        let week = [attempt(.issued, ago: 6 * day), attempt(.issued, ago: 5 * day), attempt(.issued, ago: 4 * day),
                    attempt(.started, ago: 3 * day), attempt(.issued, ago: 2 * day)]
        XCTAssertEqual(earliest(week), now - 6 * day + Policy.week)
    }

    func testPruningKeepsAWeekAndTheLastAttempt() {
        let old = attempt(.failed, ago: 8 * 86_400)
        let recent = attempt(.issued, ago: 100)
        XCTAssertEqual(Policy.pruned([old, recent], now: now), [recent])
        XCTAssertEqual(Policy.pruned([old], now: now), [old])
    }

    // MARK: - Renewal

    func testWithoutARIARenewalFallsTwoThirdsIntoTheLifetime() {
        let notBefore = now
        let notAfter = now + 90 * 86_400
        XCTAssertEqual(ACMERenewalSchedule.renewalDate(notBefore: notBefore, notAfter: notAfter, window: nil),
                       now + 60 * 86_400)
    }

    func testWithARIARenewalFallsInsideTheSuggestedWindow() {
        let window = ACMEMessages.RenewalInfo.Window(start: now + 10, end: now + 110)
        let early = ACMERenewalSchedule.renewalDate(notBefore: now, notAfter: now + 1_000, window: window,
                                                    random: { $0.lowerBound })
        let late = ACMERenewalSchedule.renewalDate(notBefore: now, notAfter: now + 1_000, window: window,
                                                   random: { $0.upperBound })
        XCTAssertEqual(early, now + 10)
        XCTAssertEqual(late, now + 110)
        let picked = ACMERenewalSchedule.renewalDate(notBefore: now, notAfter: now + 1_000, window: window)
        XCTAssertTrue((now + 10...now + 110).contains(picked))
        XCTAssertTrue(ACMERenewalSchedule.isDue(renewal: now - 1, now: now))
        XCTAssertFalse(ACMERenewalSchedule.isDue(renewal: now + 1, now: now))
    }

    func testARIDatesParseWithAndWithoutFractions() throws {
        let json = Data("{\"suggestedWindow\":{\"start\":\"2026-12-20T00:00:00Z\",\"end\":\"2026-12-21T00:00:00.5Z\"}}".utf8)
        let info = try ACMEMessages.decoder().decode(ACMEMessages.RenewalInfo.self, from: json)
        XCTAssertEqual(info.suggestedWindow.end.timeIntervalSince(info.suggestedWindow.start), 86_400.5, accuracy: 0.01)
    }
}
