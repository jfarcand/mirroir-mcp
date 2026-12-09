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
// ABOUTME: How long a pairing waits after a relay refused a request with 429 or 503: the status, Retry-After and the interval decide.
// ABOUTME: Retry-After is read by its bytes as the delay-seconds of RFC 9110, and kept as a closed form that holds no wire text.

import Foundation

/// What a Retry-After header was read as. A closed form: no text of the header is kept.
enum RetryAfterReading: Equatable, Sendable {
    /// The answer had no such header.
    case none
    /// One or more ASCII digits, at most `RelayPairingWait.retryAfterCap`.
    case seconds(Int)
    /// Digits that say more than `RelayPairingWait.retryAfterCap`, however many.
    case aboveCap
    /// Anything else: a date, a sign, a fraction, a space, nothing.
    case notDelaySeconds

    /// The seconds this reading counts as.
    var seconds: Int {
        switch self {
        case .none, .notDelaySeconds: return 0
        case .seconds(let value): return value
        case .aboveCap: return RelayPairingWait.retryAfterCap
        }
    }

    /// The reading as the log writes it. Derived from the same value as `seconds`.
    var logForm: String {
        switch self {
        case .none: return "none"
        case .seconds(let value): return "\(value) s"
        case .aboveCap: return "above \(RelayPairingWait.retryAfterCap) s (counted as \(seconds))"
        case .notDelaySeconds: return "not delay-seconds (counted as \(seconds))"
        }
    }
}

/// The waits of a pairing (RFC 8628 section 3.5, and the relay's rule for 429 and 503).
enum RelayPairingWait {

    /// The longest a pairing lasts, in seconds; a longer Retry-After counts as this.
    static let retryAfterCap = 600
    /// The interval before any `slow_down`, and of the request that starts a pairing.
    static let firstInterval = 5
    /// What each `slow_down` adds to the interval, for good.
    static let slowDownStep = 5
    /// The longest interval a pairing polls at.
    static let maxInterval = 60
    /// A refused request, or one with no answer, waits at least this many intervals.
    static let refusalIntervals = 2

    private static let digits: ClosedRange<UInt8> = 0x30...0x39
    private static let radix = 10

    /// Read a Retry-After header as delay-seconds (RFC 9110 section 10.2.3): one or more
    /// ASCII digits and nothing else. Each byte is tested, so a sign is never read as a number.
    static func read(_ header: String?) -> RetryAfterReading {
        guard let header else { return .none }
        guard !header.isEmpty else { return .notDelaySeconds }
        var value = 0
        for byte in header.utf8 {
            guard digits.contains(byte) else { return .notDelaySeconds }
            // Kept one above the cap at most, so no count of digits overflows.
            value = min(value * radix + Int(byte - digits.lowerBound), retryAfterCap + 1)
        }
        return value > retryAfterCap ? .aboveCap : .seconds(value)
    }

    /// The least seconds before the next request after a 429 or a 503: the larger of
    /// twice the interval and the Retry-After. The body is not an input.
    static func afterRefusal(_ reading: RetryAfterReading, interval: Int) -> Int {
        max(refusalIntervals * interval, reading.seconds)
    }

    /// The seconds before the next request after one that got no answer.
    static func afterNoAnswer(interval: Int) -> Int {
        refusalIntervals * interval
    }
}
