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
// ABOUTME: When the next ACME order may be placed: backoff after failures and caps under Let's Encrypt's limits
// ABOUTME: (5 failed validations per name per hour, 5 certificates per exact name set per week), from a persisted history.

import Foundation

/// Decides, from the attempts already made, when the next order may go out. Never a loop: every
/// failure pushes the next attempt further away, and the caps hold across restarts because the
/// history is kept on disk.
enum ACMEAttemptPolicy {

    /// One order, as the history keeps it.
    struct Attempt: Codable, Equatable, Sendable {
        enum Outcome: String, Codable, Sendable {
            case issued
            /// The authority's validation of the challenge failed: counts against its hourly limit.
            case failedValidation
            /// Any other failure: no answer, a refusal, a timeout.
            case failed
            /// Recorded before the order goes out and settled after it. One still `started` when the
            /// history is read was cut short (a crash, a kill, launchd restarting serve): it may have
            /// failed a validation or been issued, so it counts as both, and as a failure in a row.
            case started
        }

        let at: Date
        let hostname: String
        let directory: String
        let outcome: Outcome
    }

    /// Failed validations allowed per name in an hour; Let's Encrypt allows 5, two are kept in reserve.
    static let failedValidationsPerHour = 3
    /// Certificates ordered per name in a week; Let's Encrypt allows 5, one is kept for a manual recovery.
    static let certificatesPerWeek = 4
    /// The delay after the first failure in a row; each further failure doubles it.
    static let firstBackoff: TimeInterval = 15 * 60
    /// The longest delay between two attempts.
    static let maxBackoff: TimeInterval = 24 * 3_600
    static let hour: TimeInterval = 3_600
    static let week: TimeInterval = 7 * 24 * 3_600

    /// The earliest an order for `hostname` at `directory` may go out, or nil when it may go out now.
    static func earliestAttempt(history: [Attempt], hostname: String, directory: String, now: Date) -> Date? {
        let mine = history.filter { $0.hostname == hostname && $0.directory == directory }.sorted { $0.at < $1.at }
        var earliest: Date?
        func later(_ date: Date) {
            if date > now, date > (earliest ?? .distantPast) { earliest = date }
        }

        let failedLastHour = mine.filter {
            ($0.outcome == .failedValidation || $0.outcome == .started) && now.timeIntervalSince($0.at) < hour
        }
        if failedLastHour.count >= failedValidationsPerHour, let oldest = failedLastHour.first {
            later(oldest.at + hour)
        }
        let issuedLastWeek = mine.filter {
            ($0.outcome == .issued || $0.outcome == .started) && now.timeIntervalSince($0.at) < week
        }
        if issuedLastWeek.count >= certificatesPerWeek, let oldest = issuedLastWeek.first {
            later(oldest.at + week)
        }
        let failuresInARow = mine.reversed().prefix { $0.outcome != .issued }
        if let last = failuresInARow.first {
            later(last.at + backoff(afterFailures: failuresInARow.count))
        }
        return earliest
    }

    /// The delay after `count` failures in a row.
    static func backoff(afterFailures count: Int) -> TimeInterval {
        guard count > 0 else { return 0 }
        let doublings = min(count - 1, 16)
        return min(firstBackoff * pow(2, Double(doublings)), maxBackoff)
    }

    /// The history without what no rule looks at any more.
    static func pruned(_ history: [Attempt], now: Date) -> [Attempt] {
        let kept = history.filter { now.timeIntervalSince($0.at) < week }
        // The last attempt stays, so a run of failures older than a week still sets the backoff.
        guard kept.isEmpty, let last = history.max(by: { $0.at < $1.at }) else { return kept }
        return [last]
    }
}
