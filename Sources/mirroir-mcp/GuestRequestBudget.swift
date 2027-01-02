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
// ABOUTME: How often one share may ask the Mac for costly work, such as a whole new picture for everyone.
// ABOUTME: Kept per share, not per connection, so connecting again gives nothing back.

import Foundation
import HelperLib

/// A bucket that starts full and refills at a steady rate.
final class GuestRequestBudget: @unchecked Sendable {
    // @unchecked Sendable: `left` and `filledAt` are guarded by `lock`.

    private let capacity: Double
    private let perSecond: Double
    private let uptime: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private var left: Double
    private var filledAt: TimeInterval

    init(capacity: Int = TimingConstants.sharingCostlyRequestBurst,
         secondsEach: Int = TimingConstants.sharingCostlyRequestSeconds,
         uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.capacity = Double(capacity)
        perSecond = 1 / Double(secondsEach)
        self.uptime = uptime
        left = Double(capacity)
        filledAt = uptime()
    }

    /// Use one request. Nil when it was there to use; otherwise nothing is
    /// used, and the seconds until there is one.
    func take() -> TimeInterval? {
        let current = uptime()
        return lock.withLock {
            left = min(capacity, left + max(0, current - filledAt) * perSecond)
            filledAt = current
            guard left >= 1 else { return (1 - left) / perSecond }
            left -= 1
            return nil
        }
    }
}
