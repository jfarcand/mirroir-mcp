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
// ABOUTME: The local target of `serve --relay`: reads the ALPN of each stream's ClientHello and sends a TLS-ALPN-01 validator
// ABOUTME: to the challenge responder while an authorization is pending, and every other stream to serve's public listener.

import Foundation
import os

/// The loopback ports a relayed stream can go to. Both are set late: the public listener binds once a
/// certificate exists, the challenge responder only while an authorization is pending.
final class RelayStreamRoutes: Sendable {

    private struct Ports {
        var publicListener: UInt16?
        var challenge: UInt16?
    }

    private let ports = OSAllocatedUnfairLock(initialState: Ports())

    init(publicListener: UInt16? = nil) {
        ports.withLock { $0.publicListener = publicListener }
    }

    var publicListener: UInt16? { ports.withLock { $0.publicListener } }
    var challenge: UInt16? { ports.withLock { $0.challenge } }

    func setPublicListener(_ port: UInt16?) { ports.withLock { $0.publicListener = port } }
    func setChallenge(_ port: UInt16?) { ports.withLock { $0.challenge = port } }
}

/// Opens one routing connection per stream.
struct RelayALPNRoutingTarget: LocalTargetDialing {

    let routes: RelayStreamRoutes
    /// Where a connection to the public listener is announced before its PROXY header, as `LoopbackLocalTarget` does.
    var relayed: RelayedPeers?
    var drainTimeout: TimeInterval = RelayTunnelLimits.drainTimeout
    /// Seconds a stream may take to send a whole ClientHello before it goes to the public listener as it is.
    var helloTimeout: TimeInterval = RelayALPNRoutingConnection.defaultHelloTimeout

    func connect(preface: [UInt8], onEvent: @escaping @Sendable (LocalTargetEvent) -> Void) -> any LocalTargetConnection {
        let connection = RelayALPNRoutingConnection(target: self, preface: preface, onEvent: onEvent)
        connection.start()
        return connection
    }
}

/// One stream: accepted at once so the relay's bytes flow, held until its ClientHello says where it goes.
final class RelayALPNRoutingConnection: LocalTargetConnection, @unchecked Sendable {
    // @unchecked Sendable: every mutable property is touched on `queue` only.

    static let defaultHelloTimeout: TimeInterval = 10

    private enum Stage {
        /// Reading the ClientHello.
        case sniffing
        /// A destination is chosen; its socket is not connected yet.
        case connecting(any LocalTargetConnection)
        case routed(any LocalTargetConnection)
        case finished
    }

    private let target: RelayALPNRoutingTarget
    /// The PROXY header, for the public listener only: the challenge responder reads none.
    private let preface: [UInt8]
    private let onEvent: @Sendable (LocalTargetEvent) -> Void
    private let queue = DispatchQueue(label: "mirroir.relay.alpn")
    private var stage = Stage.sniffing
    /// The relay's writes held until the destination is connected, in order and in their own sizes,
    /// so each gets its own `wrote` event as it reaches the socket.
    private var held: [[UInt8]] = []
    /// The first bytes, for the parser; bounded by `TLSClientHelloParser.maxBytes`.
    private var hello: [UInt8] = []
    private var pendingRead: Int?
    private var pendingShutdown = false

    init(target: RelayALPNRoutingTarget, preface: [UInt8], onEvent: @escaping @Sendable (LocalTargetEvent) -> Void) {
        self.target = target
        self.preface = preface
        self.onEvent = onEvent
    }

    func start() {
        queue.async { [self] in
            onEvent(.connected)
            queue.asyncAfter(deadline: .now() + target.helloTimeout) { [weak self] in
                guard let self, case .sniffing = self.stage else { return }
                self.route(to: .publicListener)
            }
        }
    }

    func write(_ bytes: [UInt8]) {
        queue.async { [self] in
            switch stage {
            case .sniffing:
                held.append(bytes)
                hello += bytes.prefix(max(0, TLSClientHelloParser.maxBytes - hello.count))
                decide(final: hello.count >= TLSClientHelloParser.maxBytes)
            case .connecting:
                held.append(bytes)
            case .routed(let inner):
                inner.write(bytes)
            case .finished:
                break
            }
        }
    }

    func read(max: Int) {
        queue.async { [self] in
            switch stage {
            case .sniffing, .connecting: pendingRead = max
            case .routed(let inner): inner.read(max: max)
            case .finished: break
            }
        }
    }

    func shutdownWrite() {
        queue.async { [self] in
            switch stage {
            case .sniffing:
                pendingShutdown = true
                // No more bytes come: what arrived is all there is to judge.
                decide(final: true)
            case .connecting: pendingShutdown = true
            case .routed(let inner): inner.shutdownWrite()
            case .finished: break
            }
        }
    }

    func close(graceful: Bool) {
        queue.async { [self] in
            switch stage {
            case .connecting(let inner), .routed(let inner): inner.close(graceful: graceful)
            case .sniffing, .finished: break
            }
            stage = .finished
        }
    }

    /// Where a stream goes.
    enum Destination: Equatable {
        case publicListener
        case challengeResponder
    }

    /// The destination of a stream that offered `result`; nil while more bytes may finish the ClientHello.
    static func destination(of result: TLSClientHelloParser.Result) -> Destination? {
        switch result {
        case .needMore: return nil
        case .notClientHello: return .publicListener
        case .clientHello(let hello):
            // A validator offers acme-tls/1 and nothing else (RFC 8737 section 3).
            return hello.applicationProtocols == [ACMEChallengeResponder.applicationProtocol]
                ? .challengeResponder : .publicListener
        }
    }

    private func decide(final: Bool) {
        guard case .sniffing = stage else { return }
        let destination = Self.destination(of: TLSClientHelloParser.parse(hello)) ?? (final ? .publicListener : nil)
        guard let destination else { return }
        route(to: destination)
    }

    private func route(to destination: Destination) {
        let port: UInt16?
        let dialer: LoopbackLocalTarget?
        switch destination {
        case .publicListener:
            port = target.routes.publicListener
            dialer = port.map { LoopbackLocalTarget(port: $0, drainTimeout: target.drainTimeout, relayed: target.relayed) }
        case .challengeResponder:
            // Refused unless an authorization is pending.
            port = target.routes.challenge
            dialer = port.map { LoopbackLocalTarget(port: $0, drainTimeout: target.drainTimeout, relayed: nil) }
        }
        guard let dialer else { return fail() }
        let queue = self.queue
        let inner = dialer.connect(preface: destination == .publicListener ? preface : []) { [weak self] event in
            queue.async { [weak self] in self?.forward(event) }
        }
        stage = .connecting(inner)
        hello = []
    }

    /// An event of the destination's socket, on `queue`.
    private func forward(_ event: LocalTargetEvent) {
        switch (stage, event) {
        case (.connecting(let inner), .connected):
            stage = .routed(inner)
            held.forEach { inner.write($0) }
            held = []
            if let max = pendingRead { inner.read(max: max) }
            if pendingShutdown { inner.shutdownWrite() }
            pendingRead = nil
        case (.connecting, .connectFailed), (.routed, .connectFailed):
            fail()
        case (.connecting, _), (.routed, _):
            if case .connected = event { return }
            onEvent(event)
        case (.sniffing, _), (.finished, _):
            break
        }
    }

    /// The stream cannot be delivered: the session resets it.
    private func fail() {
        if case .connecting(let inner) = stage { inner.close(graceful: false) }
        stage = .finished
        held = []
        onEvent(.failed)
    }
}
