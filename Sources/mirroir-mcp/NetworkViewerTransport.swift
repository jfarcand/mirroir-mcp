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
// ABOUTME: The viewer's byte pipe over a Network.framework connection: raw TCP for VNC clients, WebSocket frames for the page.
// ABOUTME: Answers WebSocket pings and closes itself, and reports the end of the pipe exactly once.

import Foundation
import HelperLib
import Network

/// `ViewerTransport` over one accepted `NWConnection`.
final class NetworkViewerTransport: ViewerTransport, @unchecked Sendable {
    // @unchecked Sendable: `parser` and `initialBytes` are touched only on `inbound`;
    // the handlers, the flags and `pongs` are under `lock`.

    /// How RFB bytes travel on the connection.
    enum Framing {
        /// The connection is the RFB stream (native VNC).
        case raw
        /// RFB bytes travel in WebSocket binary messages (the browser page).
        case webSocket
    }

    /// Most bytes taken from the connection in one read.
    private static let readChunkBytes = 64 * 1024

    private let connection: NWConnection
    private let framing: Framing
    private let queue: DispatchQueue
    /// Where what the client sends is unwrapped and handled. Its own: `queue` is the listener's, which every
    /// other connection needs, the owner's included.
    private let inbound = DispatchQueue(label: "mirroir.viewer.inbound")
    /// Drops the relay's stream under the connection, when a relay carries it.
    private let abort: (@Sendable () -> Void)?
    private var initialBytes: [UInt8]
    private var parser: WebSocketFrameParser
    private let lock = NSLock()
    private var receiveHandler: (@Sendable ([UInt8]) -> Void)?
    private var closedHandler: (@Sendable () -> Void)?
    private var finished = false
    private var pongs = WebSocketPongs()

    /// - Parameters:
    ///   - connection: An accepted connection, started on `queue` or not yet started.
    ///   - initialBytes: Bytes already read past the HTTP upgrade request.
    ///   - maxMessageBytes: Longest WebSocket message taken from the client.
    ///   - abort: Drops the relay's stream under the connection (`RelayedPeers.abort(for:)`).
    init(connection: NWConnection, framing: Framing, queue: DispatchQueue, initialBytes: [UInt8] = [],
         maxMessageBytes: Int = WebSocketFrameParser.defaultMaxMessageBytes, abort: (@Sendable () -> Void)? = nil) {
        self.abort = abort
        self.connection = connection
        self.framing = framing
        self.queue = queue
        self.initialBytes = initialBytes
        parser = WebSocketFrameParser(maxMessageBytes: maxMessageBytes)
    }

    func start(receive: @escaping @Sendable ([UInt8]) -> Void, closed: @escaping @Sendable () -> Void) {
        // Cut before it started: whoever cut it ends the session.
        let isOpen = lock.withLock { () -> Bool in
            guard !finished else { return false }
            receiveHandler = receive
            closedHandler = closed
            return true
        }
        guard isOpen else { return }
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.finish()
            default: break
            }
        }
        if connection.state == .setup { connection.start(queue: queue) }
        inbound.async { [self] in
            let early = initialBytes
            initialBytes = []
            if !early.isEmpty { deliver(early) }
            read()
        }
    }

    func send(_ bytes: [UInt8], completion: @escaping @Sendable () -> Void) {
        let wire = framing == .webSocket ? WebSocketFraming.binary(bytes) : bytes
        connection.send(content: Data(wire), completion: .contentProcessed { _ in completion() })
    }

    /// End the pipe once what was already sent has left: a refusal written
    /// just before the close still reaches the client.
    func close() {
        if !lock.withLock({ finished }) {
            if framing == .webSocket {
                sendControlThenCancel(WebSocketFraming.close(code: WebSocketFraming.CloseCode.normal))
            } else {
                let connection = self.connection
                connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                                completion: .contentProcessed { _ in connection.cancel() })
                giveUpSoon()
            }
        }
        finish()
    }

    func cut() {
        // First, or the tunnel reads the end of the connection and lets what it holds finish.
        abort?()
        connection.forceCancel()
        finish()
    }

    func keepAlive() {
        guard framing == .webSocket, !lock.withLock({ finished }) else { return }
        let ping = WebSocketFraming.frame(opcode: WebSocketFraming.Opcode.ping, payload: [])
        connection.send(content: Data(ping), completion: .contentProcessed { _ in })
    }

    /// Runs on `inbound`, and again only once what was read is handled.
    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.readChunkBytes) {
            [weak self] data, _, isComplete, error in
            let isLast = isComplete || error != nil
            self?.inbound.async { [weak self] in
                guard let self, !self.lock.withLock({ self.finished }) else { return }
                if let data, !data.isEmpty { self.deliver([UInt8](data)) }
                if isLast {
                    self.connection.cancel()
                    self.finish()
                } else {
                    self.read()
                }
            }
        }
    }

    /// Runs on `inbound`: hand bytes to the session, unwrapping WebSocket frames.
    private func deliver(_ bytes: [UInt8]) {
        guard let receive = lock.withLock({ receiveHandler }) else { return }
        guard framing == .webSocket else {
            receive(bytes)
            return
        }
        parser.append(bytes)
        do {
            while let message = try parser.next() {
                switch message {
                case .binary(let payload):
                    receive(payload)
                case .ping(let payload):
                    if let next = lock.withLock({ pongs.pinged(payload) }) { sendPong(next) }
                case .pong:
                    break
                case .close:
                    sendControlThenCancel(WebSocketFraming.close(code: WebSocketFraming.CloseCode.normal))
                    finish()
                    return
                }
            }
        } catch let error as WebSocketError {
            DebugLog.log("viewer", "WebSocket closed: \(error)")
            sendControlThenCancel(WebSocketFraming.close(code: error.closeCode))
            finish()
        } catch {
            connection.cancel()
            finish()
        }
    }

    private func sendPong(_ payload: [UInt8]) {
        let pong = WebSocketFraming.frame(opcode: WebSocketFraming.Opcode.pong, payload: payload)
        connection.send(content: Data(pong), completion: .contentProcessed { [weak self] error in
            guard error == nil, let self, let next = lock.withLock({ self.pongs.left() }) else { return }
            sendPong(next)
        })
    }

    private func sendControlThenCancel(_ frame: [UInt8]) {
        let connection = self.connection
        connection.send(content: Data(frame), completion: .contentProcessed { _ in connection.cancel() })
        giveUpSoon()
    }

    /// A client that reads nothing would keep the connection, and the relay's stream under it, for as long as
    /// it likes: whatever it has not taken by then is dropped. Does nothing to one that is gone.
    private func giveUpSoon() {
        queue.asyncAfter(deadline: .now() + TimingConstants.viewerCloseGraceSeconds) { [connection, abort] in
            abort?()
            connection.forceCancel()
        }
    }

    /// Report the end of the pipe, once.
    private func finish() {
        let closed: (@Sendable () -> Void)? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            defer {
                receiveHandler = nil
                closedHandler = nil
            }
            return closedHandler
        }
        closed?()
    }
}
