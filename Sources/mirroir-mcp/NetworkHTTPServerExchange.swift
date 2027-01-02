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
// ABOUTME: One connection's request as the HTTP listener reads it, and the responder's view of it.
// ABOUTME: Split from NetworkHTTPServer.swift to keep that file within the size limit.

import Foundation
import Network
import os

extension NetworkHTTPServer {

    /// One connection's request as it arrives. Every field but `departure` is
    /// touched on `queue` only; `peer` is set there once, before the responder reads it.
    final class Exchange: @unchecked Sendable {
        let connection: NWConnection
        /// The client's address, known once the connection's first bytes are in.
        var peer: PeerAddress?
        /// The place this connection holds among its address's share, when it holds one.
        var shareKey: String?
        /// The connection became usable: on a public listener, its TLS handshake finished.
        var established = false
        /// When it was accepted, on the system's uptime clock.
        let openedAt = ProcessInfo.processInfo.systemUptime
        /// Counts the times bytes arrived, so an idle check knows whether it is stale.
        var activity = 0
        /// When bytes last arrived, on the system's uptime clock.
        var lastActivity = ProcessInfo.processInfo.systemUptime
        /// A request on it proved a valid access token. Set and read on `queue` only.
        var authenticated = false
        var buffer = Data()
        /// The headers, parsed once when the blank line arrives.
        var head: HTTPRequestHead?
        /// The whole request is in and waits for, or has, its answer.
        var requestComplete = false
        /// It is never closed to make room for another.
        var keepsItsPlace: Bool { authenticated || requestComplete }
        /// Nothing more is read or answered: refused, timed out, or closed.
        var closed = false
        /// The event stream's head has been sent.
        var streaming = false
        /// Whether the client closed before its answer, and what runs when it
        /// does; read and set from the responder's thread too.
        let departure = OSAllocatedUnfairLock(initialState: Departure())

        struct Departure {
            var departed = false
            var hooks: [@Sendable () -> Void] = []
        }

        init(_ connection: NWConnection) { self.connection = connection }

        /// The client left: run what waits on that, once.
        func markDeparted() {
            let hooks = departure.withLock { state -> [@Sendable () -> Void] in
                guard !state.departed else { return [] }
                state.departed = true
                defer { state.hooks = [] }
                return state.hooks
            }
            hooks.forEach { $0() }
        }
    }

    /// The responder's view of one exchange.
    final class Channel: HTTPExchangeChannel, @unchecked Sendable {
        private let exchange: Exchange
        private weak var server: NetworkHTTPServer?

        init(_ exchange: Exchange, server: NetworkHTTPServer) {
            self.exchange = exchange
            self.server = server
        }

        var isAbandoned: Bool { exchange.departure.withLock { $0.departed } }

        var peer: PeerAddress { exchange.peer ?? NetworkHTTPServer.peer(of: exchange.connection.endpoint) }

        func onAbandon(_ hook: @escaping @Sendable () -> Void) {
            let runNow = exchange.departure.withLock { state -> Bool in
                if state.departed { return true }
                state.hooks.append(hook)
                return false
            }
            if runNow { hook() }
        }

        func sendEvent(_ json: Data) {
            server?.queue.async { [exchange, weak server] in server?.stream(SSEFrame.event(json), on: exchange) }
        }
    }
}
