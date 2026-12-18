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
// ABOUTME: How the approval desk shares its places among client parties: a fair share, never first come first served.
// ABOUTME: A party's only place is never given up; only its newest second place can be.

import Foundation

/// Decides where a new authorization request goes. Pure: it reads the
/// parties of the waiting requests and returns a decision.
enum ApprovalPlaces {

    enum Decision: Equatable, Sendable {
        /// A place is free.
        case take
        /// Every place is taken: the request at this index of the waiting
        /// requests gives its place up.
        case evict(index: Int)
        /// The party holds its own share, or no place can be given up.
        case refuse
    }

    /// When every place is taken, a party holding more than one place gives
    /// up its newest. A party's only place is never given up, so each party
    /// that holds one keeps it, and keeping a request out takes as many
    /// parties as there are places.
    ///
    /// - Parameters:
    ///   - newcomer: The party of the request being opened, as `OAuthRateLimiter.addressKey` names it.
    ///   - holders: The parties of the waiting requests, oldest first.
    ///   - total: Places in all.
    ///   - perAddress: Places one party may hold.
    static func decide(newcomer: String, holders: [String], total: Int, perAddress: Int) -> Decision {
        var held: [String: Int] = [:]
        holders.forEach { held[$0, default: 0] += 1 }
        guard held[newcomer, default: 0] < perAddress else { return .refuse }
        guard holders.count >= total else { return .take }
        // The newest place of a party that holds more than one.
        guard let index = holders.indices.last(where: { holders[$0] != newcomer && held[holders[$0], default: 0] > 1 })
        else { return .refuse }
        return .evict(index: index)
    }
}
