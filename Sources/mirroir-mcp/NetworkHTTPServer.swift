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

    /// Connections served at once unless the listener's limits say otherwise;
    /// one past this is answered 503 and closed.
    static let maxConnections = 16
    /// How long a connection may take to send its whole request.
    static let readTimeout: TimeInterval = 30
    /// Most bytes taken from a connection in one read.
    private static let readChunkBytes = 64 * 1024

    private let requestedMode: ListenerMode
    private let readTimeout: TimeInterval
    private let limits: ConnectionLimits
    private let onFailure: @Sendable (String) -> Void
    /// Accepts connections and guards `listener`, `openConnections` and every `Exchange`.
    let queue = DispatchQueue(label: "mirroir.serve.network")
    /// Runs the responder, one request at a time in the order they completed,
    /// so a long tool call never stalls accepting or refusing other connections.
    private let responderQueue = DispatchQueue(label: "mirroir.serve.responder")
    /// Runs the responder for `.authorization` requests, so an OAuth client
    /// is answered while a tool call holds `responderQueue`.
    private let authQueue = DispatchQueue(label: "mirroir.serve.authorization")
    /// Runs the responder for guests' requests.
    private let guestQueue = DispatchQueue(label: "mirroir.serve.guests")
    private var listener: NWListener?
    /// The responder the running listener answers with, kept for a certificate swap.
    private var responder: HTTPResponder?
    private var openConnections = 0
    /// The connections open now, so a full listener can choose one to close.
    private var live: [ObjectIdentifier: Exchange] = [:]
    /// The places each client address holds among the open connections.
    private var shares = AddressShares()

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
    ///   - limits: The handshake and idle limits of a connection whose request is awaited.
    ///   - onFailure: Called with the reason when a listener that had started stops serving.
    init(mode: ListenerMode, readTimeout: TimeInterval = NetworkHTTPServer.readTimeout,
         limits: ConnectionLimits = .none, onFailure: @escaping @Sendable (String) -> Void) {
        self.requestedMode = mode
        self.readTimeout = readTimeout
        self.limits = limits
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
        guard case .publicTLS(_, _, let relayed) = requestedMode else { throw IdentitySwapError.notPublic }
        let running = queue.sync { (listener, responder) }
        guard let old = running.0, let responder = running.1 else { throw IdentitySwapError.notRunning }
        let port = old.port?.rawValue ?? requestedMode.port
        ListenerMode.stopAndWait(old)
        let stillRunning = queue.sync { () -> Bool in
            if self.listener === old { self.listener = nil }
            return self.listener == nil && self.responder != nil
        }
        guard stillRunning else { return }
        let fresh = try bind(.publicTLS(port: port, identity: identity, relayed: relayed), responder: responder)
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

    /// The client of a connection: the address a relayed connection's PROXY
    /// header stated, otherwise the address it came from.
    private func client(of connection: NWConnection) -> PeerAddress {
        if case .publicTLS(_, _, let relayed?) = requestedMode,
           let source = RelayedPeers.Source(connection.endpoint),
           let client = relayed.client(behind: source) {
            return client
        }
        return Self.peer(of: connection.endpoint)
    }

    /// Where a request on `connection` that proves an access token is
    /// reported: the relay tunnel that made the connection, when one did.
    private func authenticationReport(of connection: NWConnection) -> HTTPAuthenticationReport {
        guard case .publicTLS(_, _, let relayed?) = requestedMode else { return .ignored }
        return relayed.authenticationReport(for: connection.endpoint)
    }

    /// Runs on `queue`.
    private func accept(_ connection: NWConnection, responder: HTTPResponder) {
        let exchange = Exchange(connection)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                exchange.established = true
                // A relayed connection's client is known now: its header came before the handshake.
                guard let self, self.admit(exchange) else { return }
                self.watchIdle(exchange)
                self.close(exchange, after: self.limits.head) { $0.head != nil }
            case .failed:
                connection.cancel()
            case .cancelled:
                self?.openConnections -= 1
                self?.live[ObjectIdentifier(exchange)] = nil
                self?.releaseShare(of: exchange)
                exchange.closed = true
                exchange.markDeparted()
                connection.stateUpdateHandler = nil
            default:
                break
            }
        }
        openConnections += 1
        live[ObjectIdentifier(exchange)] = exchange
        connection.start(queue: queue)
        // The share is judged first: what one address sends past it is dropped, and takes no answer.
        // A relayed connection's client is known only once it is ready, so it
        // is held to the total alone; a direct one may take a busier address's place.
        let relayed = mayBeRelayed(connection)
        guard relayed || admit(exchange) else { return }
        guard relayed ? openConnections <= limits.maxConnections : hasRoom(for: exchange) else {
            return refuseFull(exchange)
        }
        // A connection that has not sent its request by the deadline is closed
        // without an answer: there is no request to answer. The deadline is
        // absolute, so bytes that trickle in do not extend it.
        //
        // The timers hold the exchange weakly: the socket of a connection
        // cancelled before it was ever ready closes only when the connection
        // is released, and a timer still to fire would keep it open until then.
        queue.asyncAfter(deadline: .now() + readTimeout) { [weak exchange] in
            guard let exchange, !exchange.requestComplete, !exchange.closed else { return }
            exchange.closed = true
            exchange.connection.cancel()
        }
        if let establish = limits.establish {
            // A connection that has not finished its handshake by then never will usefully.
            queue.asyncAfter(deadline: .now() + establish) { [weak exchange] in
                guard let exchange, !exchange.established, !exchange.closed else { return }
                exchange.closed = true
                exchange.connection.cancel()
            }
        }
        read(exchange, responder: responder)
    }

    /// Runs on `queue`. Whether the listener has room for `exchange`: under
    /// its total, or once a connection of a busier address that has proved
    /// no access token, and has no whole request, gives its place up.
    private func hasRoom(for exchange: Exchange) -> Bool {
        guard openConnections > limits.maxConnections else { return true }
        guard limits.maxPerAddress != nil, let key = exchange.shareKey else { return false }
        let held = live.values.filter { $0 !== exchange && !$0.closed && $0.shareKey != nil }
        let candidates = held.map {
            ConnectionEviction.Held(address: $0.shareKey ?? "", idleSince: $0.lastActivity,
                                    protected: $0.authenticated || $0.requestComplete)
        }
        guard let index = ConnectionEviction.victim(for: key, among: candidates) else { return false }
        held[index].closed = true
        held[index].connection.cancel()
        return true
    }

    /// Runs on `queue`. Answers 503 to a connection past the total.
    private func refuseFull(_ exchange: Exchange) {
        finish(exchange, with: .text(503, "Too many connections."))
        // A connection that never finishes its handshake never takes the answer either,
        // and must not keep the listener past its total: it is closed all the same.
        queue.asyncAfter(deadline: .now() + (limits.establish ?? readTimeout)) { [weak exchange] in
            exchange?.connection.cancel()
        }
    }

    /// Whether the connection may be the relay tunnel's, whose client is
    /// stated by a header that has not been read when it is accepted.
    private func mayBeRelayed(_ connection: NWConnection) -> Bool {
        guard case .publicTLS(_, _, _?) = requestedMode else { return false }
        return RelayedPeers.Source(connection.endpoint) != nil
    }

    /// Runs on `queue`. Counts the connection under its client's address,
    /// once. A connection of an address that already holds its share is
    /// closed without an answer, and false is returned.
    private func admit(_ exchange: Exchange) -> Bool {
        guard let share = limits.maxPerAddress, exchange.shareKey == nil, !exchange.closed else { return true }
        guard let key = shares.take(for: client(of: exchange.connection).host, limit: share) else {
            exchange.closed = true
            exchange.connection.cancel()
            return false
        }
        exchange.shareKey = key
        return true
    }

    /// Runs on `queue`. Gives back the place the connection held, once.
    private func releaseShare(of exchange: Exchange) {
        guard let key = exchange.shareKey else { return }
        exchange.shareKey = nil
        shares.give(key)
    }

    /// Runs on `queue`. Closes the connection when nothing arrives for the
    /// idle limit while its request is awaited.
    private func watchIdle(_ exchange: Exchange) {
        guard let idle = limits.idle else { return }
        exchange.activity += 1
        let seen = exchange.activity
        queue.asyncAfter(deadline: .now() + idle) { [weak exchange] in
            guard let exchange, exchange.activity == seen, !exchange.requestComplete, !exchange.closed else { return }
            exchange.closed = true
            exchange.connection.cancel()
        }
    }

    /// Runs on `queue`. Closes the connection when `done` is still false
    /// `seconds` from now; nil sets no limit.
    private func close(_ exchange: Exchange, after seconds: TimeInterval?, unless done: @escaping (Exchange) -> Bool) {
        guard let seconds else { return }
        queue.asyncAfter(deadline: .now() + seconds) { [weak exchange] in
            guard let exchange, !done(exchange), !exchange.closed else { return }
            exchange.closed = true
            exchange.connection.cancel()
        }
    }

    /// Runs on `queue`. Reads until the request is whole, refused, or given up on.
    private func read(_ exchange: Exchange, responder: HTTPResponder) {
        exchange.connection.receive(minimumIncompleteLength: 1, maximumLength: Self.readChunkBytes) {
            [weak self] data, _, isComplete, error in
            guard let self, !exchange.closed else { return }
            if let data, !data.isEmpty {
                exchange.buffer.append(data)
                exchange.lastActivity = ProcessInfo.processInfo.systemUptime
                if exchange.peer == nil { exchange.peer = self.client(of: exchange.connection) }
                self.watchIdle(exchange)
            }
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
                    let tunnel = self.authenticationReport(of: exchange.connection)
                    // A connection that proved an access token never gives its place up. The mark is
                    // set on `queue`, where every other field of the exchange is read and written: a
                    // report may come from the responder's thread.
                    let queue = self.queue
                    let report = HTTPAuthenticationReport { [weak exchange] in
                        queue.async { exchange?.authenticated = true }
                        tunnel.authenticated()
                    }
                    switch responder.upgrade(request, report) {
                    case .refused(let response)?:
                        return self.finish(exchange, with: response)
                    case .accepted(let takeOver)?:
                        let leftover = [UInt8](exchange.buffer.suffix(from: exchange.buffer.startIndex + head.bodyOffset))
                        return self.handOver(exchange, leftover: leftover, to: takeOver)
                    case nil:
                        break
                    }
                    if let refusal = responder.refuse(request, report) {
                        return self.finish(exchange, with: refusal)
                    }
                    exchange.head = head
                    self.close(exchange, after: self.limits.bodyDeadline(forLength: head.contentLength)) {
                        $0.requestComplete
                    }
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
        case .guest: laneQueue = guestQueue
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
    func stream(_ bytes: Data, on exchange: Exchange) {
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
        live[ObjectIdentifier(exchange)] = nil
        releaseShare(of: exchange)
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
