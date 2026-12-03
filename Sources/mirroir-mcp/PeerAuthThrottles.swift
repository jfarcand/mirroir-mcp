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
// ABOUTME: One AuthThrottle per client address, so wrong guesses from one host never hold back another host.
// ABOUTME: Bounded memory: past its address cap, the address used least recently is forgotten.

import Foundation
import HelperLib

/// A failure brake per peer. An IPv6 host usually owns a whole /64, so its
/// addresses share one brake (`OAuthRateLimiter.addressKey`).
///
/// Session accumulator: the map is under `lock`; each brake guards itself.
final class PeerAuthThrottles: @unchecked Sendable {

    private struct Entry {
        let throttle: AuthThrottle
        /// When the brake was last asked for, as a counter: higher is more recent.
        var lastUse: UInt64
    }

    private let maxPeers: Int
    private let make: @Sendable () -> AuthThrottle

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var uses: UInt64 = 0

    /// - Parameters:
    ///   - maxPeers: Addresses tracked at once; past it the least recently used is dropped.
    ///   - make: Builds the brake of an address seen for the first time.
    init(maxPeers: Int, make: @escaping @Sendable () -> AuthThrottle) {
        self.maxPeers = max(1, maxPeers)
        self.make = make
    }

    /// The brake of `peer`, made on first use.
    func throttle(for peer: PeerAddress) -> AuthThrottle {
        let key = OAuthRateLimiter.addressKey(peer.host)
        return lock.withLock {
            uses += 1
            if var entry = entries[key] {
                entry.lastUse = uses
                entries[key] = entry
                return entry.throttle
            }
            if entries.count >= maxPeers, let oldest = entries.min(by: { $0.value.lastUse < $1.value.lastUse }) {
                entries[oldest.key] = nil
            }
            let throttle = make()
            entries[key] = Entry(throttle: throttle, lastUse: uses)
            return throttle
        }
    }

    /// Addresses tracked now.
    var trackedCount: Int { lock.withLock { entries.count } }
}
