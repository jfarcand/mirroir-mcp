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
// ABOUTME: The limits NetworkHTTPServer puts on a connection whose request is still awaited, and how it names a peer.
// ABOUTME: Split from NetworkHTTPServer.swift to keep that file within the size limit.

import Foundation
import HelperLib
import Network

extension NetworkHTTPServer {

    /// Limits on a connection whose request is still awaited, beside the
    /// read deadline. A public listener sets both: anyone can open a
    /// connection to it and say nothing.
    struct ConnectionLimits: Equatable, Sendable {
        /// Seconds an accepted connection has to become usable: on a public
        /// listener, to finish its TLS handshake. Nil sets no limit.
        var establish: TimeInterval?
        /// Seconds a connection may stay silent while its request is awaited.
        /// A request that is whole is not idle, however long its answer
        /// takes; neither is an event stream or an upgraded connection.
        var idle: TimeInterval?
        /// Connections served at once; one past this is answered 503 and closed.
        var maxConnections = NetworkHTTPServer.maxConnections
        /// Connections one client address may hold at once; one past this is
        /// closed without an answer, which on a public listener spares the
        /// handshake. Nil sets no share: every connection of a loopback
        /// listener comes from the same address.
        var maxPerAddress: Int?
        /// Seconds a usable connection has to send its whole head, counted
        /// once: bytes that trickle in do not extend it. Nil sets no limit.
        var head: TimeInterval?
        /// Seconds a connection keeps its place on a full listener without a
        /// whole request or an access token; then it gives it up to any
        /// newcomer. Nil: only to a less busy address.
        var placeKept: TimeInterval?
        /// Bytes per second a declared body must arrive at, at the least,
        /// once its head is in. Nil sets no limit.
        var minimumBodyRate: Int?
        /// Seconds a body of any length is given beside its minimum rate: more
        /// than a lost packet's retransmission, so a small body is never cut short.
        var bodyGrace = TimeInterval(TimingConstants.serveBodyGraceSeconds)

        static let none = ConnectionLimits(establish: nil, idle: nil)

        /// Seconds a body of `length` bytes may take once its head is in; nil when no rate is set.
        func bodyDeadline(forLength length: Int) -> TimeInterval? {
            guard let minimumBodyRate, minimumBodyRate > 0 else { return nil }
            return bodyGrace + TimeInterval(length) / TimeInterval(minimumBodyRate)
        }
    }

    /// How many open connections each client address holds. An address is
    /// counted as `OAuthRateLimiter.addressKey` names it: an IPv4 address
    /// whole, an IPv6 address by its /48.
    struct AddressShares {
        private var held: [String: Int] = [:]

        /// Take a place for `host` unless its address already holds `limit`.
        /// - Returns: The key to give back when the connection closes, or nil when refused.
        mutating func take(for host: String, limit: Int) -> String? {
            let key = OAuthRateLimiter.addressKey(host)
            guard held[key, default: 0] < limit else { return nil }
            held[key, default: 0] += 1
            return key
        }

        /// Give back the place taken under `key`.
        mutating func give(_ key: String) {
            guard let count = held[key] else { return }
            held[key] = count > 1 ? count - 1 : nil
        }

        /// Addresses that hold at least one place.
        var addressCount: Int { held.count }
    }

    /// The address a connection came from: an IPv4 peer of a dual-stack
    /// listener is named in its IPv4 form, and an IPv6 scope is dropped.
    static func peer(of endpoint: NWEndpoint) -> PeerAddress {
        guard case .hostPort(let host, _) = endpoint else { return PeerAddress(host: "\(endpoint)") }
        switch host {
        case .ipv4(let address):
            return PeerAddress(host: "\(address)")
        case .ipv6(let address):
            if let mapped = address.asIPv4 { return PeerAddress(host: "\(mapped)") }
            let text = "\(address)"
            return PeerAddress(host: String(text.prefix { $0 != "%" }))
        case .name(let name, _):
            return PeerAddress(host: name)
        @unknown default:
            return PeerAddress(host: "\(host)")
        }
    }
}
