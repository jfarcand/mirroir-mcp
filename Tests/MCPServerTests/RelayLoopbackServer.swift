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
// ABOUTME: An in-test relay endpoint on loopback: a TLS listener that speaks WebSocket, or answers the upgrade with a fixed status.
// ABOUTME: Real sockets and a real TLS handshake with a test CA, so the tunnel's URLSession transport is exercised as shipped.

import Foundation
import Network
import XCTest
@testable import mirroir_mcp

/// One accepted WebSocket connection of the in-test relay.
final class RelayServerConnection: @unchecked Sendable {
    // @unchecked Sendable: `received` is guarded by `lock`; NWConnection is thread-safe.
    private let connection: NWConnection
    private let lock = NSLock()
    private var received: [RelayTunnelFrame] = []
    private var closedFlag = false
    /// Called on the connection's queue with each frame the connector sends.
    var onFrame: (@Sendable (RelayTunnelFrame, RelayServerConnection) -> Void)?

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    var frames: [RelayTunnelFrame] { lock.withLock { received } }
    var isClosed: Bool { lock.withLock { closedFlag } }

    /// The TLS version the client and this listener agreed on.
    var tlsVersion: tls_protocol_version_t? {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else {
            return nil
        }
        return sec_protocol_metadata_get_negotiated_tls_protocol_version(metadata.securityProtocolMetadata)
    }

    func start() {
        connection.start(queue: .global())
        receiveNext()
    }

    private func receiveNext() {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                as? NWProtocolWebSocket.Metadata
            if error != nil || metadata?.opcode == .close || (data == nil && context == nil) {
                self.lock.withLock { self.closedFlag = true }
                return
            }
            if metadata?.opcode == .binary, let data, let frame = try? RelayTunnelCodec.decode(Array(data)) {
                self.lock.withLock { self.received.append(frame) }
                self.onFrame?(frame, self)
            }
            self.receiveNext()
        }
    }

    func send(_ frame: RelayTunnelFrame) {
        guard let bytes = try? RelayTunnelCodec.encode(frame) else {
            return XCTFail("the test relay sent a frame the codec refuses")
        }
        send(raw: bytes)
    }

    /// One binary message of any bytes, valid frame or not.
    func send(raw bytes: [UInt8]) {
        send(Data(bytes), opcode: .binary)
    }

    func sendText(_ text: String) {
        send(Data(text.utf8), opcode: .text)
    }

    private func send(_ data: Data, opcode: NWProtocolWebSocket.Opcode) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: opcode)
        let context = NWConnection.ContentContext(identifier: "message", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
    }

    func drop() {
        connection.forceCancel()
    }
}

/// The in-test relay endpoint.
final class RelayLoopbackServer: @unchecked Sendable {
    // @unchecked Sendable: mutable state is guarded by `lock`.

    enum Behaviour {
        /// Upgrade to WebSocket, selecting `subprotocol` (nil selects none).
        case webSocket(subprotocol: String?)
        /// Answer the upgrade request with this status line and close.
        case status(Int)
    }

    /// The listener's leaf certificate.
    enum Certificate {
        /// Valid now, for `localhost`.
        case valid
        /// For `localhost`, with a validity that is over.
        case expired
        /// Valid now, for `anotherName` and not for `localhost`.
        case forAnotherName
    }

    /// The subject alternative name of a certificate that is not for the name dialled.
    static let anotherName = "DNS:other.relay.example"

    let certificates: TLSTestCertificates
    let port: UInt16
    private let listener: NWListener
    private let lock = NSLock()
    private var accepted: [RelayServerConnection] = []
    private var upgradeHeaders: [[(name: String, value: String)]] = []
    private var offered: [[String]] = []

    /// - Parameters:
    ///   - maximumTLS: Caps the listener's TLS version, to play a relay that is too old.
    ///   - requiresClientCertificate: The listener asks the connector for a certificate and refuses to go on without.
    ///   - certificate: What the listener's certificate is, under its own valid root.
    init(behaviour: Behaviour = .webSocket(subprotocol: RelayTunnelLimits.subprotocol),
         maximumTLS: tls_protocol_version_t? = nil, requiresClientCertificate: Bool = false,
         certificate: Certificate = .valid,
         onConnection: @escaping @Sendable (RelayServerConnection) -> Void = { _ in }) throws {
        certificates = try TLSTestCertificates()
        switch certificate {
        case .valid: try certificates.makeChain()
        case .expired: try certificates.makeChain(leaf: .expired)
        case .forAnotherName: try certificates.makeChain(subjectAltName: Self.anotherName)
        }
        let identity = try TLSIdentityLoader.load(certificatePath: certificates.path("fullchain.pem"),
                                                  keyPath: certificates.path("leaf.key"))
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity.identity)
        if let maximumTLS {
            sec_protocol_options_set_max_tls_protocol_version(tls.securityProtocolOptions, maximumTLS)
        }
        if requiresClientCertificate {
            sec_protocol_options_set_peer_authentication_required(tls.securityProtocolOptions, true)
        }
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        parameters.requiredLocalEndpoint = LoopbackListener.localEndpoint(port: 0)
        let box = Box()
        if case .webSocket(let subprotocol) = behaviour {
            let webSocket = NWProtocolWebSocket.Options()
            webSocket.autoReplyPing = true
            webSocket.maximumMessageSize = 1 << 20
            webSocket.setClientRequestHandler(.global()) { subprotocols, headers in
                box.server?.record(subprotocols: subprotocols, headers: headers)
                return NWProtocolWebSocket.Response(status: .accept, subprotocol: subprotocol)
            }
            parameters.defaultProtocolStack.applicationProtocols.insert(webSocket, at: 0)
        }
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { connection in
            switch behaviour {
            case .webSocket:
                let accepted = RelayServerConnection(connection)
                box.server?.lock.withLock { box.server?.accepted.append(accepted) }
                onConnection(accepted)
                accepted.start()
            case .status(let status):
                connection.start(queue: .global())
                connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { _, _, _, _ in
                    let answer = "HTTP/1.1 \(status) Refused\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in
                        connection.cancel()
                    })
                }
            }
        }
        listener.start(queue: .global())
        guard ready.wait(timeout: .now() + 5) == .success, let bound = listener.port?.rawValue else {
            throw CocoaError(.featureUnsupported)
        }
        port = bound
        box.server = self
    }

    /// Lets the listener's handlers, made before `self` exists, reach it.
    private final class Box: @unchecked Sendable {
        weak var server: RelayLoopbackServer?
    }

    private func record(subprotocols: [String], headers: [(name: String, value: String)]) {
        lock.withLock {
            offered.append(subprotocols)
            upgradeHeaders.append(headers)
        }
    }

    var connections: [RelayServerConnection] { lock.withLock { accepted } }
    /// The header names of each upgrade request, lower-case.
    var upgradeHeaderNames: [Set<String>] { lock.withLock { upgradeHeaders.map { Set($0.map { $0.name.lowercased() }) } } }
    var offeredSubprotocols: [[String]] { lock.withLock { offered } }

    /// `https://localhost:<port>`, the URL the connector dials.
    var url: String { "https://localhost:\(port)" }
    /// The PEM file of the root that signed the listener's certificate.
    var rootFile: String { certificates.path("root.pem") }

    func stop() {
        listener.cancel()
        connections.forEach { $0.drop() }
        certificates.remove()
    }
}

/// A TCP listener on loopback that echoes what it reads and closes when its peer does.
final class EchoListener: @unchecked Sendable {
    // @unchecked Sendable: `count` is guarded by `lock`.
    let port: UInt16
    private let listener: NWListener
    private let lock = NSLock()
    private var count = 0

    var connectionCount: Int { lock.withLock { count } }

    init() throws {
        listener = try NWListener(using: LoopbackListener.parameters(port: 0))
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        let counter = Counter()
        listener.newConnectionHandler = { connection in
            counter.increment()
            connection.start(queue: .global())
            Self.echo(connection)
        }
        listener.start(queue: .global())
        guard ready.wait(timeout: .now() + 5) == .success, let bound = listener.port?.rawValue else {
            throw CocoaError(.featureUnsupported)
        }
        port = bound
        counter.owner = self
    }

    private final class Counter: @unchecked Sendable {
        weak var owner: EchoListener?
        func increment() { owner?.lock.withLock { owner?.count += 1 } }
    }

    private static func echo(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
            if let data, !data.isEmpty {
                connection.send(content: data, completion: .contentProcessed { _ in
                    if isComplete { connection.cancel() } else { echo(connection) }
                })
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                echo(connection)
            }
        }
    }

    func stop() {
        listener.cancel()
    }
}

/// A TCP listener on loopback that keeps what its one peer sends, or leaves it unread.
final class SinkListener: @unchecked Sendable {
    // @unchecked Sendable: mutable state is guarded by `lock`.
    let port: UInt16
    private let listener: NWListener
    private let lock = NSLock()
    private var bytes = 0
    private var ended = false
    private var accepted: NWConnection?

    /// Bytes read so far.
    var received: Int { lock.withLock { bytes } }
    /// Whether the peer's stream ended, with FIN or with an error.
    var isEnded: Bool { lock.withLock { ended } }
    var hasPeer: Bool { lock.withLock { accepted != nil } }
    /// Where the accepted connection comes from.
    var peerEndpoint: NWEndpoint? { lock.withLock { accepted?.endpoint } }

    /// - Parameter reads: false plays a peer that stopped reading; `startReading` wakes it.
    init(reads: Bool) throws {
        listener = try NWListener(using: LoopbackListener.parameters(port: 0))
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        let box = Box()
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            box.owner?.lock.withLock { box.owner?.accepted = connection }
            if reads { box.owner?.read(connection) }
        }
        listener.start(queue: .global())
        guard ready.wait(timeout: .now() + 5) == .success, let bound = listener.port?.rawValue else {
            throw CocoaError(.featureUnsupported)
        }
        port = bound
        box.owner = self
    }

    private final class Box: @unchecked Sendable {
        weak var owner: SinkListener?
    }

    func startReading() {
        if let connection = lock.withLock({ accepted }) { read(connection) }
    }

    private func read(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            self.lock.withLock {
                self.bytes += data?.count ?? 0
                if isComplete || error != nil { self.ended = true }
            }
            if isComplete || error != nil { connection.cancel() } else { self.read(connection) }
        }
    }

    func stop() {
        listener.cancel()
        lock.withLock { accepted }?.cancel()
    }
}
