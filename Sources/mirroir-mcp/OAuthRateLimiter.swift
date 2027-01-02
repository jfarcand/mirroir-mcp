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
// ABOUTME: Fixed-window request limits per OAuth endpoint and client party: an IPv4 address, or an IPv6 /48 (one site).
// ABOUTME: Bounded memory: past its address cap, ended windows are dropped first, then the oldest.

import Darwin
import Foundation
import HelperLib

/// Caps how often one party may call each OAuth endpoint, so the authorize
/// page and the token endpoint cannot be hammered. A party is an IPv4
/// address, or an IPv6 /48: a site is usually given a whole /48, so every
/// /64 inside it shares one count.
///
/// Session accumulator: all state is under `lock`; the clock is injected.
final class OAuthRateLimiter: @unchecked Sendable {

    /// The endpoints counted separately.
    enum Endpoint: Hashable, Sendable, CaseIterable {
        case metadata
        case authorize
        /// The page of one stored authorization request: its loads and the codes it sends.
        case approval
        /// `/oauth/token` and `/oauth/revoke`.
        case token
        /// `/oauth/register`.
        case register
        /// A guest's pages, for each address.
        case guestPage
        /// What a guest's page asks, and the picture's socket, for each share.
        case guestState, guestSocket
        /// The owner's sharing page, for a browser that is not signed in.
        case ownerPage
    }

    enum Decision: Equatable, Sendable {
        case allowed
        /// Refused; the window ends in `retryAfter` whole seconds.
        case limited(retryAfter: Int)
    }

    /// The requests per window each endpoint allows by default.
    static let standardLimits: [Endpoint: Int] = [
        .metadata: TimingConstants.oauthMetadataRequestsPerWindow,
        .authorize: TimingConstants.oauthAuthorizeRequestsPerWindow,
        .approval: TimingConstants.oauthApprovalRequestsPerWindow,
        .token: TimingConstants.oauthTokenRequestsPerWindow,
        .register: TimingConstants.oauthRegisterRequestsPerWindow,
        .guestPage: TimingConstants.sharingPagesPerWindow,
        .guestState: TimingConstants.sharingStatesPerWindow,
        .guestSocket: TimingConstants.sharingSocketsPerWindow,
        .ownerPage: TimingConstants.sharingPagesPerWindow,
    ]

    /// Bytes of an IPv6 address that name its party: the /48, one site.
    private static let ipv6PrefixBytes = 6

    private struct Key: Hashable {
        let endpoint: Endpoint
        let address: String
    }

    private struct Window {
        let start: TimeInterval
        var count: Int
    }

    private let limits: [Endpoint: Int]
    private let window: TimeInterval
    private let maxAddresses: Int
    private let now: @Sendable () -> TimeInterval

    private let lock = NSLock()
    private var windows: [Key: Window] = [:]

    init(limits: [Endpoint: Int] = OAuthRateLimiter.standardLimits,
         window: TimeInterval = TimeInterval(TimingConstants.oauthRateWindowSeconds),
         maxAddresses: Int = TimingConstants.oauthRateLimiterMaxAddresses,
         now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.limits = limits
        self.window = window
        self.maxAddresses = maxAddresses
        self.now = now
    }

    /// Count one request to `endpoint` from `peer`, and say whether it may proceed.
    func admit(_ endpoint: Endpoint, from peer: PeerAddress) -> Decision {
        admit(endpoint, party: Self.addressKey(peer.host))
    }

    /// Count one request to `endpoint` under the name `party`.
    func admit(_ endpoint: Endpoint, party: String) -> Decision {
        guard let limit = limits[endpoint] else { return .allowed }
        let key = Key(endpoint: endpoint, address: party)
        return lock.withLock {
            let current = now()
            var entry = windows[key].flatMap { current - $0.start < window ? $0 : nil }
                ?? Window(start: current, count: 0)
            guard entry.count < limit else {
                return .limited(retryAfter: max(1, Int((entry.start + window - current).rounded(.up))))
            }
            entry.count += 1
            windows[key] = entry
            prune(at: current)
            return .allowed
        }
    }

    /// The party a count is kept under: an IPv4 address as is (also when
    /// written IPv4-mapped), an IPv6 address as its /48 prefix. Every
    /// per-client count of the OAuth endpoints, the approval desk and the
    /// public listener's connection share is kept under it.
    static func addressKey(_ host: String) -> String {
        let bare = host.split(separator: "%", maxSplits: 1).first.map(String.init) ?? host
        var v4 = in_addr()
        if inet_pton(AF_INET, bare, &v4) == 1 { return bare }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, bare, &v6) == 1 else { return bare }
        let bytes = withUnsafeBytes(of: &v6) { Array($0) }
        let mappedPrefix: [UInt8] = Array(repeating: 0, count: 10) + [0xFF, 0xFF]
        if Array(bytes.prefix(12)) == mappedPrefix {
            return bytes.suffix(4).map(String.init).joined(separator: ".")
        }
        return bytes.prefix(ipv6PrefixBytes).map { String(format: "%02x", $0) }.joined() + "::/48"
    }

    /// Keep at most `maxAddresses` windows: ended ones go first, then the oldest.
    private func prune(at current: TimeInterval) {
        guard windows.count > maxAddresses else { return }
        windows = windows.filter { current - $0.value.start < window }
        guard windows.count > maxAddresses else { return }
        let oldest = windows.sorted { $0.value.start < $1.value.start }.prefix(windows.count - maxAddresses)
        oldest.forEach { windows[$0.key] = nil }
    }
}
