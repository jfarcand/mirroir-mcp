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
// ABOUTME: An in-test relay's two planes for tunnel tests on loopback: the handshake by the relay's rules, and a TCP
// ABOUTME: listener whose every client becomes one stream of the tunnel, its bytes copied both ways unchanged.

import Network
import XCTest
@testable import mirroir_mcp

/// The data plane of the in-test relay: each TCP client becomes one
/// stream of the tunnel, its bytes copied both ways unchanged.
final class InTestRelayClientSide: @unchecked Sendable {
    // @unchecked Sendable: every property is guarded by `lock`.
    let port: UInt16
    private let listener: NWListener
    private let lock = NSLock()
    private var tunnel: RelayServerConnection?
    private var clients: [UInt32: NWConnection] = [:]
    private var nextID: UInt32 = 1
    private var fromClients: [UInt8] = []
    private var toClients: [UInt8] = []
    private var authenticatedStreams: [UInt32] = []

    /// The streams the connector said a request authenticated on, in order.
    var authenticated: [UInt32] { lock.withLock { authenticatedStreams } }

    /// Every byte the relay copied, per direction: all it ever sees of a stream.
    var copied: (fromClients: [UInt8], toClients: [UInt8]) { lock.withLock { (fromClients, toClients) } }

    /// The name every stream's OPEN carries.
    private let deviceHostname: String

    /// - Parameter host: The loopback address clients dial: `::1` for a client that resolves
    ///   `*.localhost` to IPv6 first, as Pebble's validator does.
    init(deviceHostname: String = TestRelay.deviceHostname, host: String = LoopbackListener.host) throws {
        self.deviceHostname = deviceHostname
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: .any)
        parameters.acceptLocalOnly = true
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        let box = Box()
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { connection in box.owner?.accept(connection) }
        listener.start(queue: .global())
        guard ready.wait(timeout: .now() + 5) == .success, let bound = listener.port?.rawValue else {
            throw CocoaError(.featureUnsupported)
        }
        port = bound
        box.owner = self
    }

    private final class Box: @unchecked Sendable {
        weak var owner: InTestRelayClientSide?
    }

    func attach(_ tunnel: RelayServerConnection) {
        lock.withLock { self.tunnel = tunnel }
    }

    private func accept(_ connection: NWConnection) {
        // Clients arrive concurrently; the OPEN goes out under the lock that numbers the stream,
        // because the connector refuses a stream ID lower than one it has seen, as the relay's own rule.
        let (streamID, tunnel) = lock.withLock { () -> (UInt32, RelayServerConnection?) in
            defer { nextID += 1 }
            clients[nextID] = connection
            self.tunnel?.send(.open(streamID: nextID, TunnelHarness.open(sni: deviceHostname)))
            return (nextID, self.tunnel)
        }
        guard let tunnel else { return connection.cancel() }
        connection.start(queue: .global())
        read(connection, streamID: streamID, tunnel: tunnel)
    }

    private func read(_ connection: NWConnection, streamID: UInt32, tunnel: RelayServerConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: RelayTunnelLimits.maxPayload) {
            [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.lock.withLock { self.fromClients += data }
                tunnel.send(.data(streamID: streamID, Array(data)))
            }
            if isComplete {
                tunnel.send(.close(streamID: streamID))
            } else if error != nil {
                tunnel.send(reset(streamID, .cancelled))
            } else {
                self.read(connection, streamID: streamID, tunnel: tunnel)
            }
        }
    }

    /// A stream frame from the connector.
    func handle(_ frame: RelayTunnelFrame) {
        let client = lock.withLock { clients[frame.streamID] }
        switch frame {
        case .data(_, let bytes):
            lock.withLock { toClients += bytes }
            client?.send(content: Data(bytes), completion: .idempotent)
        case .close:
            client?.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
        case .reset:
            client?.forceCancel()
        case .authenticated(let streamID):
            lock.withLock { authenticatedStreams.append(streamID) }
        default:
            break
        }
    }

    func stop() {
        listener.cancel()
        lock.withLock { clients.values }.forEach { $0.forceCancel() }
    }
}

/// The control plane of the in-test relay: the handshake, by the relay's rules.
final class InTestRelayControlSide: @unchecked Sendable {
    // @unchecked Sendable: every property is guarded by `lock`.
    private let lock = NSLock()
    private var relay: TestRelay
    private var hello: RelayTunnelFrame.Hello?
    private var readyFlag = false

    /// - Parameters:
    ///   - enrolled: The key of a Mac the relay already knows, if any.
    ///   - token: An enrolment token the relay takes once, as the one a pairing delivers.
    init(enrolled key: (any RelayDeviceKey)? = nil, deviceHostname: String = TestRelay.deviceHostname,
         token: String? = nil) {
        var relay = TestRelay()
        relay.relayHostname = "localhost"
        relay.limits = .init(deviceHostname: deviceHostname, maxStreams: 8, initialWindow: 1_048_576,
                             pingIntervalSecs: 20, idleTimeoutSecs: 60)
        if let key, let thumbprint = RelayTunnelSignature.thumbprint(publicKey: key.publicKey) {
            relay.enrolled.insert(thumbprint)
        }
        if let token { relay.validTokens = [Array(token.utf8)] }
        self.relay = relay
    }

    var isReady: Bool { lock.withLock { readyFlag } }

    /// Answer a handshake frame; false for any other frame.
    func handle(_ frame: RelayTunnelFrame, _ connection: RelayServerConnection) -> Bool {
        switch frame {
        case .hello(let hello):
            connection.send(lock.withLock { () -> RelayTunnelFrame in
                self.hello = hello
                return relay.challenge
            })
            return true
        case .auth(let auth):
            if let answer = lock.withLock({ hello.map { relay.answer(hello: $0, auth: auth) } }) {
                connection.send(answer)
                lock.withLock { readyFlag = true }
            }
            return true
        default:
            return false
        }
    }
}
