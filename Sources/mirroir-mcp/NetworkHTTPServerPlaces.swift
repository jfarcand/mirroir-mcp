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
// ABOUTME: Who has a place on a listener: the share of an address, the total, and who gives a place up when it is full.
// ABOUTME: Split from NetworkHTTPServer.swift to keep that file within the size limit.

import Foundation
import Network

extension NetworkHTTPServer {

    /// Runs on `queue`. Whether the listener has room for `exchange`: under
    /// its total, or once another connection, one that has proved no access
    /// token and has no whole request, gives its place up. A busier address's
    /// does; then, for anyone, one that had its time to send a request.
    func hasRoom(for exchange: Exchange) -> Bool {
        guard openConnections > limits.maxConnections else { return true }
        let held = live.values.filter { $0 !== exchange && !$0.closed }
        let victim = busierAddressVictim(for: exchange, among: held) ?? overdueVictim(among: held)
        victim?.closed = true
        victim?.connection.cancel()
        return victim != nil
    }

    private func busierAddressVictim(for exchange: Exchange, among held: [Exchange]) -> Exchange? {
        guard limits.maxPerAddress != nil, let key = exchange.shareKey else { return nil }
        let known = held.filter { $0.shareKey != nil }
        let candidates = known.map {
            ConnectionEviction.Held(address: $0.shareKey ?? "", idleSince: $0.lastActivity, protected: $0.keepsItsPlace)
        }
        return ConnectionEviction.victim(for: key, among: candidates).map { known[$0] }
    }

    private func overdueVictim(among held: [Exchange]) -> Exchange? {
        guard let time = limits.placeKept else { return nil }
        let candidates = held.map { ConnectionEviction.Opened(at: $0.openedAt, protected: $0.keepsItsPlace) }
        return ConnectionEviction.overdue(among: candidates, after: time, now: ProcessInfo.processInfo.systemUptime)
            .map { held[$0] }
    }

    /// Runs on `queue`. Answers 503 to a connection past the total.
    func refuseFull(_ exchange: Exchange) {
        finish(exchange, with: .text(503, "Too many connections."))
        // A connection that never finishes its handshake never takes the answer either,
        // and must not keep the listener past its total: it is closed all the same.
        queue.asyncAfter(deadline: .now() + (limits.establish ?? readTimeout)) { [weak exchange] in
            exchange?.connection.cancel()
        }
    }

    /// Whether the connection may be the relay tunnel's, whose client is
    /// stated by a header that has not been read when it is accepted.
    func mayBeRelayed(_ connection: NWConnection) -> Bool {
        guard case .publicTLS(_, _, _?) = requestedMode else { return false }
        return RelayedPeers.Source(connection.endpoint) != nil
    }

    /// Runs on `queue`. Counts the connection under its client's address,
    /// once. An address that already holds its share gives up its own
    /// connection that had its time to send a request, so that one that says
    /// nothing keeps out nobody behind the same address; with none, the new
    /// connection is closed without an answer, and false is returned.
    func admit(_ exchange: Exchange) -> Bool {
        guard let share = limits.maxPerAddress, exchange.shareKey == nil, !exchange.closed else { return true }
        let host = client(of: exchange.connection).host
        guard let key = shares.take(for: host, limit: share) ?? takeOverdue(for: host, limit: share) else {
            exchange.closed = true
            exchange.connection.cancel()
            return false
        }
        exchange.shareKey = key
        return true
    }

    private func takeOverdue(for host: String, limit: Int) -> String? {
        let address = OAuthRateLimiter.addressKey(host)
        guard let victim = overdueVictim(among: live.values.filter { $0.shareKey == address && !$0.closed }) else { return nil }
        victim.closed = true
        victim.connection.cancel()
        releaseShare(of: victim)
        return shares.take(for: host, limit: limit)
    }

    /// Runs on `queue`. Gives back the place the connection held, once.
    func releaseShare(of exchange: Exchange) {
        guard let key = exchange.shareKey else { return }
        exchange.shareKey = nil
        shares.give(key)
    }
}
