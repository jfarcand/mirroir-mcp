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
// ABOUTME: Which open connection gives its place up when the public listener is full: the fair share the approval desk uses.
// ABOUTME: Only a connection of a busier address that proved no access token and has no whole request is ever closed.

import Foundation

extension NetworkHTTPServer {

    /// Chooses the connection a full listener closes for a newcomer. Pure.
    enum ConnectionEviction {

        /// What the choice reads of one open connection.
        struct Held: Equatable, Sendable {
            /// Its client's address key.
            let address: String
            /// When bytes last arrived on it, on the uptime clock.
            let idleSince: TimeInterval
            /// It proved a valid access token, or its request is whole and answered: never closed.
            let protected: Bool
        }

        /// The index of the connection to close for a newcomer from
        /// `newcomer`: the one idle longest, among those not protected, of the
        /// busiest address that holds more connections than the newcomer's.
        /// Nil when none may be closed.
        static func victim(for newcomer: String, among held: [Held]) -> Int? {
            var counts: [String: Int] = [:]
            held.forEach { counts[$0.address, default: 0] += 1 }
            let own = counts[newcomer, default: 0]
            let open = held.indices.filter { !held[$0].protected && counts[held[$0].address, default: 0] > own }
            guard let busiest = open.map({ counts[held[$0].address, default: 0] }).max() else { return nil }
            return open.filter { counts[held[$0].address, default: 0] == busiest }
                .min { held[$0].idleSince < held[$1].idleSince }
        }
    }
}
