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
// ABOUTME: When a certificate is renewed: at a random point of the window the authority suggests through ARI (RFC 9773),
// ABOUTME: or, when it offers none, two thirds into the certificate's lifetime.

import Foundation

/// Picks the moment to renew a certificate.
enum ACMERenewalSchedule {

    /// The share of its lifetime a certificate is served before renewal without ARI.
    static let lifetimeFraction = 2.0 / 3.0

    /// When to renew a certificate valid from `notBefore` to `notAfter`.
    ///
    /// - Parameters:
    ///   - window: The window ARI suggested, or nil.
    ///   - random: Returns a value in the range it is given; tests pass a fixed one.
    static func renewalDate(notBefore: Date, notAfter: Date, window: ACMEMessages.RenewalInfo.Window?,
                            random: (ClosedRange<Double>) -> Double = { Double.random(in: $0) }) -> Date {
        if let window, window.end >= window.start {
            // RFC 9773 section 4.2: a uniformly random time within the window.
            let span = window.end.timeIntervalSince(window.start)
            return window.start + random(0...1) * span
        }
        return notBefore + notAfter.timeIntervalSince(notBefore) * lifetimeFraction
    }

    /// Whether a certificate scheduled for `renewal` is due at `now`.
    static func isDue(renewal: Date, now: Date) -> Bool {
        renewal <= now
    }
}
