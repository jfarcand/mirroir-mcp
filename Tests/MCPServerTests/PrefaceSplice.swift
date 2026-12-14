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
// ABOUTME: A loopback TCP hop that writes fixed bytes to its upstream before it copies a client's bytes both ways.
// ABOUTME: It stands where the relay tunnel's local connection stands: a PROXY header first, then the client's TLS.

import Foundation
import Network
@testable import mirroir_mcp

/// Each client that connects to `port` gets one plain TCP connection to
/// `upstream`, which starts with `preface`; after that the hop only copies.
final class PrefaceSplice: @unchecked Sendable {
    // @unchecked Sendable: set up in init, then read-only.

    let port: UInt16
    private let listener: NWListener
    private let queue = DispatchQueue(label: "preface-splice")

    /// - Parameters:
    ///   - upstream: The loopback port the hop connects to.
    ///   - preface: The bytes written first on every upstream connection.
    ///   - peers: When given, each upstream connection announces its source port there
    ///     before it writes, as the tunnel does.
    ///   - onAuthenticated: What an announced connection runs when the listener
    ///     admits a request on it with a valid access token.
    init(upstream: UInt16, preface: [UInt8], announcingTo peers: RelayedPeers?,
         onAuthenticated: @escaping @Sendable () -> Void = {}) throws {
        listener = try NWListener(using: LoopbackListener.parameters(port: 0))
        let ready = DispatchSemaphore(value: 0)
        let queue = self.queue
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { client in
            let server = NWConnection(to: LoopbackListener.localEndpoint(port: upstream), using: .tcp)
            server.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let peers, let source = RelayedPeers.Source(server.currentPath?.localEndpoint) {
                        peers.announce(source, onAuthenticated: onAuthenticated)
                    }
                    if !preface.isEmpty { server.send(content: Data(preface), completion: .idempotent) }
                    client.start(queue: queue)
                    Self.copy(from: client, to: server)
                    Self.copy(from: server, to: client)
                case .failed, .cancelled:
                    client.cancel()
                default:
                    break
                }
            }
            server.start(queue: queue)
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let bound = listener.port?.rawValue else {
            throw NWError.posix(.EADDRNOTAVAIL)
        }
        port = bound
    }

    private static func copy(from source: NWConnection, to sink: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
            if let data, !data.isEmpty { sink.send(content: data, completion: .idempotent) }
            if isComplete || error != nil {
                sink.cancel()
                source.cancel()
            } else {
                copy(from: source, to: sink)
            }
        }
    }

    func stop() {
        listener.cancel()
    }
}
