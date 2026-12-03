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
// ABOUTME: An HTTP/1.1 listener on Network.framework, on loopback or public behind TLS: one request per connection.
// ABOUTME: Bounds what a client can hold open: a connection cap, a read deadline, and the parser's size limits.

import Foundation
import HelperLib
import Network
import os

/// Why the listener could not start.
enum HTTPServerError: LocalizedError, Equatable {
    case portInUse(UInt16)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .portInUse(let port): return "Port \(port) is in use. Choose another port."
        case .failed(let reason): return "The listener could not start: \(reason)"
        }
    }
}

/// Serves HTTP in one `ListenerMode`: clear text on `127.0.0.1`, where the
/// requests may carry the static token and screen contents, or TLS on every
/// interface for public mode. A public listener's certificate can be replaced
/// while it runs.
///
/// Requests are answered one at a time, in the order their last byte arrived;
/// requests on the `.authorization` lane have a queue of their own.
/// A request whose client closes the connection while it waits or runs is
/// marked abandoned, which cancels its call: work nobody waits for stops. A
/// reply can stream server-sent events before it ends. A request the
/// responder upgrades leaves HTTP: its connection is handed over whole.
final class NetworkHTTPServer: HTTPServing, @unchecked Sendable {

    /// Connections served at once; one past this is answered 503 and closed.
    static let maxConnections = 16
    /// How long a connection may take to send its whole request.
    static let readTimeout: TimeInterval = 30
    /// Most bytes taken from a connection in one read.
    private static let readChunkBytes = 64 * 1024

    private let requestedMode: ListenerMode
    private let readTimeout: TimeInterval
    private let onFailure: @Sendable (String) -> Void
    /// Accepts connections and guards `listener`, `openConnections` and every `Exchange`.
    private let queue = DispatchQueue(label: "mirroir.serve.network")
    /// Runs the responder, one request at a time in the order they completed,
    /// so a long tool call never stalls accepting or refusing other connections.
    private let responderQueue = DispatchQueue(label: "mirroir.serve.responder")
    /// Runs the responder for `.authorization` requests, so an OAuth client
    /// is answered while a tool call holds `responderQueue`.
    private let authQueue = DispatchQueue(label: "mirroir.serve.authorization")
    private var listener: NWListener?
    /// The responder the running listener answers with, kept for a certificate swap.
    private var responder: HTTPResponder?
    private var openConnections = 0

    /// Why a running listener's certificate could not be replaced.
    enum IdentitySwapError: LocalizedError, Equatable {
        case notPublic
        case notRunning

        var errorDescription: String? {
            switch self {
            case .notPublic: return "Only a public TLS listener has a certificate to replace."
            case .notRunning: return "The listener is not running."
            }
        }
    }

    /// - Parameters:
    ///   - mode: Where to bind; port 0 lets the system choose a free one.
    ///   - readTimeout: How long a connection may take to send its request.
    ///   - onFailure: Called with the reason when a listener that had started stops serving.
    init(mode: ListenerMode, readTimeout: TimeInterval = NetworkHTTPServer.readTimeout,
         onFailure: @escaping @Sendable (String) -> Void) {
        self.requestedMode = mode
        self.readTimeout = readTimeout
        self.onFailure = onFailure
    }

    var boundPort: UInt16? {
        queue.sync { listener?.port?.rawValue }
    }

    func start(responder: HTTPResponder) throws {
        let listener = try bind(requestedMode, responder: responder)
        queue.sync {
            self.listener = listener
            self.responder = responder
        }
    }

    func stop() {
        queue.sync {
            ListenerMode.stop(listener)
            listener = nil
            responder = nil
        }
    }

    /// Serve `identity` from now on: the listener is closed, its port
    /// released, and a new one bound on the same port. Connections already
    /// accepted keep the certificate they were served. Must not be called on
    /// the listener's queue. When `stop` runs during the swap, the fresh
    /// listener is closed instead of installed, so nothing serves after `stop`.
    ///
    /// - Throws: `IdentitySwapError` for a listener that is not a running
    ///   public one; `HTTPServerError` when the port cannot be bound again.
    func replaceIdentity(_ identity: TLSIdentity) throws {
        guard case .publicTLS = requestedMode else { throw IdentitySwapError.notPublic }
        let running = queue.sync { (listener, responder) }
        guard let old = running.0, let responder = running.1 else { throw IdentitySwapError.notRunning }
        let port = old.port?.rawValue ?? requestedMode.port
        ListenerMode.stopAndWait(old)
        let stillRunning = queue.sync { () -> Bool in
            if self.listener === old { self.listener = nil }
            return self.listener == nil && self.responder != nil
        }
        guard stillRunning else { return }
        let fresh = try bind(.publicTLS(port: port, identity: identity), responder: responder)
        let installed = queue.sync { () -> Bool in
            guard self.listener == nil, self.responder != nil else { return false }
            self.listener = fresh
            return true
        }
        if !installed { ListenerMode.stop(fresh) }
    }

    private func bind(_ mode: ListenerMode, responder: HTTPResponder) throws -> NWListener {
        try mode.start(
            queue: queue,
            newConnection: { [weak self] connection in self?.accept(connection, responder: responder) },
            onFailure: onFailure)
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

    /// One connection's request as it arrives. Every field but `departure` is
    /// touched on `queue` only.
    private final class Exchange: @unchecked Sendable {
        let connection: NWConnection
        var buffer = Data()
        /// The headers, parsed once when the blank line arrives.
        var head: HTTPRequestHead?
        /// The whole request is in and waits for, or has, its answer.
        var requestComplete = false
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
    private final class Channel: HTTPExchangeChannel, @unchecked Sendable {
        private let exchange: Exchange
        private weak var server: NetworkHTTPServer?

        init(_ exchange: Exchange, server: NetworkHTTPServer) {
            self.exchange = exchange
            self.server = server
        }

        var isAbandoned: Bool { exchange.departure.withLock { $0.departed } }

        var peer: PeerAddress { NetworkHTTPServer.peer(of: exchange.connection.endpoint) }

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

    /// Runs on `queue`.
    private func accept(_ connection: NWConnection, responder: HTTPResponder) {
        let exchange = Exchange(connection)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed:
                connection.cancel()
            case .cancelled:
                self?.openConnections -= 1
                exchange.closed = true
                exchange.markDeparted()
                connection.stateUpdateHandler = nil
            default:
                break
            }
        }
        openConnections += 1
        connection.start(queue: queue)
        guard openConnections <= Self.maxConnections else {
            finish(exchange, with: .text(503, "Too many connections."))
            return
        }
        // A connection that has not sent its request by the deadline is closed
        // without an answer: there is no request to answer. The deadline is
        // absolute, so bytes that trickle in do not extend it.
        queue.asyncAfter(deadline: .now() + readTimeout) {
            guard !exchange.requestComplete, !exchange.closed else { return }
            exchange.closed = true
            connection.cancel()
        }
        read(exchange, responder: responder)
    }

    /// Runs on `queue`. Reads until the request is whole, refused, or given up on.
    private func read(_ exchange: Exchange, responder: HTTPResponder) {
        exchange.connection.receive(minimumIncompleteLength: 1, maximumLength: Self.readChunkBytes) {
            [weak self] data, _, isComplete, error in
            guard let self, !exchange.closed else { return }
            if let data { exchange.buffer.append(data) }
            let peerGone = isComplete || error != nil

            if exchange.head == nil {
                switch HTTPRequestParser.head(of: exchange.buffer) {
                case .incomplete:
                    break
                case .rejected(let response):
                    return self.finish(exchange, with: response)
                case .parsed(let head):
                    // Path, method, origin and token are judged now, so a
                    // request that will be refused never has its body read.
                    let request = head.request(body: Data())
                    switch responder.upgrade(request) {
                    case .refused(let response)?:
                        return self.finish(exchange, with: response)
                    case .accepted(let takeOver)?:
                        let leftover = [UInt8](exchange.buffer.suffix(from: exchange.buffer.startIndex + head.bodyOffset))
                        return self.handOver(exchange, leftover: leftover, to: takeOver)
                    case nil:
                        break
                    }
                    if let refusal = responder.refuse(request) {
                        return self.finish(exchange, with: refusal)
                    }
                    exchange.head = head
                }
            }
            if let head = exchange.head, let body = HTTPRequestParser.body(of: head, in: exchange.buffer) {
                exchange.requestComplete = true
                exchange.buffer = Data()
                self.answer(head.request(body: body), on: exchange, responder: responder)
                if peerGone { self.abandon(exchange) } else { self.watchForClose(exchange) }
                return
            }
            if peerGone {
                exchange.closed = true
                exchange.connection.cancel()
            } else {
                self.read(exchange, responder: responder)
            }
        }
    }

    /// Runs on `queue`. Hands the request to the responder on its lane's
    /// queue, in arrival order within that lane.
    private func answer(_ request: HTTPRequest, on exchange: Exchange, responder: HTTPResponder) {
        let channel = Channel(exchange, server: self)
        let laneQueue: DispatchQueue
        switch responder.lane(request) {
        case .device: laneQueue = responderQueue
        case .authorization: laneQueue = authQueue
        }
        laneQueue.async {
            let reply = responder.respond(request, channel)
            self.queue.async {
                guard !exchange.closed else { return }
                switch reply {
                case .whole(let response):
                    self.finish(exchange, with: response)
                case .streamEnded:
                    self.endStream(exchange)
                }
            }
        }
    }

    /// Runs on `queue`. Sends `bytes` on the event stream, opening it with its
    /// head first and keeping it alive while it is quiet.
    private func stream(_ bytes: Data, on exchange: Exchange) {
        guard !exchange.closed else { return }
        if !exchange.streaming {
            exchange.streaming = true
            exchange.connection.send(content: SSEFrame.head, completion: .contentProcessed { _ in })
            keepAlive(exchange)
        }
        exchange.connection.send(content: bytes, completion: .contentProcessed { _ in })
    }

    /// Runs on `queue`. A comment on the stream every interval while it is open.
    private func keepAlive(_ exchange: Exchange) {
        queue.asyncAfter(deadline: .now() + SSEFrame.keepAliveInterval) { [weak self] in
            guard let self, !exchange.closed else { return }
            exchange.connection.send(content: SSEFrame.keepAlive, completion: .contentProcessed { _ in })
            self.keepAlive(exchange)
        }
    }

    /// Runs on `queue`. The last event is out: close the stream once it is sent.
    private func endStream(_ exchange: Exchange) {
        exchange.closed = true
        let connection = exchange.connection
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
    }

    /// Runs on `queue`. While a request waits for its answer, the only thing
    /// its connection can say is that the client left. A client that closes
    /// its sending side and still waits looks the same and is treated the
    /// same: for a server that taps a phone, running a call nobody waits for
    /// is the worse mistake.
    private func watchForClose(_ exchange: Exchange) {
        exchange.connection.receive(minimumIncompleteLength: 1, maximumLength: Self.readChunkBytes) {
            [weak self] _, _, isComplete, error in
            guard let self, !exchange.closed else { return }
            if isComplete || error != nil {
                self.abandon(exchange)
            } else {
                self.watchForClose(exchange)
            }
        }
    }

    /// Runs on `queue`. The client left before its answer: its call is still
    /// handed to the responder in turn, which is told nobody is waiting.
    private func abandon(_ exchange: Exchange) {
        exchange.closed = true
        exchange.connection.cancel()
        exchange.markDeparted()
    }

    /// Runs on `queue`. The connection leaves HTTP: it no longer counts
    /// against the cap or the read deadline, and its new owner sees its state.
    private func handOver(_ exchange: Exchange, leftover: [UInt8], to takeOver: HTTPUpgrade.TakeOver) {
        exchange.closed = true
        exchange.requestComplete = true
        exchange.buffer = Data()
        exchange.connection.stateUpdateHandler = nil
        openConnections -= 1
        takeOver(exchange.connection, leftover, queue)
    }

    /// Runs on `queue`. Writes the response and closes the connection.
    private func finish(_ exchange: Exchange, with response: HTTPResponse) {
        exchange.closed = true
        let connection = exchange.connection
        connection.send(content: response.serialized(), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
