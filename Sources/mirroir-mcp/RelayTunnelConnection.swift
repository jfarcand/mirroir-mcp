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
// ABOUTME: Runs one relay tunnel: wires a transport, the local target and a clock to the RelayTunnelSession state machine.
// ABOUTME: Everything happens on one serial queue; outgoing frames wait in one queue where a PONG goes ahead of DATA.

import Foundation
import HelperLib

/// One tunnel from dial to end. Make one per attempt.
final class RelayTunnelConnection: @unchecked Sendable {
    // @unchecked Sendable: every mutable property is touched on `queue` only.

    /// What the connection needs from the system.
    struct Dependencies: Sendable {
        let dialer: any RelayTransportDialing
        let localTarget: any LocalTargetDialing
        let scheduler: any RelayScheduling
    }

    /// How the tunnel went, for the reconnect rules.
    struct Result: Equatable, Sendable {
        let end: RelayTunnelEnd
        /// Whether AUTH was sent.
        let authSent: Bool
        /// Seconds spent in READY; nil when the handshake did not finish.
        let readyFor: TimeInterval?
    }

    /// Seconds between two clock ticks of the state machine.
    static let tickInterval: TimeInterval = 0.5
    /// Seconds the frames queued when the tunnel ended get to leave before
    /// the transport is closed anyway: the drain time, so the last DATA and
    /// CLOSE of a stream are not cut by a relay that reads slowly.
    static let closeFlushTimeout: TimeInterval = RelayTunnelLimits.drainTimeout

    private let endpoint: RelayEndpoint
    private let dependencies: Dependencies
    private let queue: DispatchQueue
    private let onReady: @Sendable (RelayTunnelFrame.Ready) -> Void
    private let onEnd: @Sendable (Result) -> Void
    private var session: RelayTunnelSession
    private var transport: (any RelayTransport)?
    private var locals: [UInt32: any LocalTargetConnection] = [:]
    private var outgoing: [[UInt8]] = []
    private var sending = false
    private var closeWhenFlushed = false
    private var transportClosed = false
    private var ticker: (any RelayScheduled)?
    private var closeTimer: (any RelayScheduled)?

    /// - Parameters:
    ///   - queue: The serial queue everything runs on; `onReady` and `onEnd` are called on it.
    init(endpoint: RelayEndpoint, config: RelayTunnelSession.Config, key: any RelayDeviceKey,
         dependencies: Dependencies, queue: DispatchQueue,
         onReady: @escaping @Sendable (RelayTunnelFrame.Ready) -> Void,
         onEnd: @escaping @Sendable (Result) -> Void) {
        self.endpoint = endpoint
        self.dependencies = dependencies
        self.queue = queue
        self.onReady = onReady
        self.onEnd = onEnd
        session = RelayTunnelSession(config: config, key: key)
    }

    /// Dial the relay and run the tunnel until it ends.
    func start() {
        queue.async { [self] in
            ticker = dependencies.scheduler.repeating(every: Self.tickInterval) { [weak self] in
                self?.queue.async { self?.feed(.tick) }
            }
            transport = dependencies.dialer.dial(endpoint) { [weak self] event in
                self?.queue.async { self?.receive(event) }
            }
        }
    }

    /// Ask for a planned shutdown: GOAWAY(NO_ERROR), then close once no stream is left.
    func shutdown() {
        queue.async { [self] in feed(.shutdown) }
    }

    private func receive(_ event: RelayTransportEvent) {
        switch event {
        case .opened: feed(.opened)
        case .binary(let message): feed(.binary(message))
        case .text: feed(.text)
        case .oversize: feed(.oversize)
        case .ended(let end):
            transportClosed = true
            feed(.transportEnded(end))
        }
    }

    private func feed(_ input: RelayTunnelSession.Input) {
        for action in session.handle(input, now: dependencies.scheduler.now()) {
            perform(action)
        }
    }

    private func perform(_ action: RelayTunnelSession.Action) {
        switch action {
        case .send(let frame):
            enqueue(frame)
        case .closeTransport:
            closeWhenFlushed = true
            closeTimer = dependencies.scheduler.schedule(after: Self.closeFlushTimeout) { [weak self] in
                self?.queue.async { self?.closeTransport() }
            }
            pump()
        case .ready(let ready):
            onReady(ready)
        case .connectLocal(let streamID, let preface):
            locals[streamID] = dependencies.localTarget.connect(preface: preface) { [weak self] event in
                self?.queue.async { self?.feed(.local(streamID: streamID, event)) }
            }
        case .readLocal(let streamID, let max):
            locals[streamID]?.read(max: max)
        case .writeLocal(let streamID, let bytes):
            locals[streamID]?.write(bytes)
        case .shutdownLocalWrite(let streamID):
            locals[streamID]?.shutdownWrite()
        case .closeLocal(let streamID, let graceful):
            locals.removeValue(forKey: streamID)?.close(graceful: graceful)
        case .ended(let end):
            ticker?.cancel()
            ticker = nil
            let now = dependencies.scheduler.now()
            onEnd(Result(end: end, authSent: session.authSent, readyFor: session.readyAt.map { now - $0 }))
        }
    }

    private func enqueue(_ frame: RelayTunnelFrame) {
        guard let message = try? RelayTunnelCodec.encode(frame) else {
            DebugLog.persist("relay", "a \(frame.type) frame had no valid encoding and was not sent")
            return
        }
        // A PONG goes ahead of every frame not yet handed to the transport.
        if case .pong = frame {
            outgoing.insert(message, at: 0)
        } else {
            outgoing.append(message)
        }
        pump()
    }

    private func pump() {
        guard !sending, !transportClosed else { return }
        guard !outgoing.isEmpty else {
            if closeWhenFlushed { closeTransport() }
            return
        }
        guard let transport else { return }
        sending = true
        // Held strongly: the last frames of a tunnel that has ended must still leave, then the transport close.
        transport.send(outgoing.removeFirst()) { [self] _ in
            queue.async { [self] in
                sending = false
                pump()
            }
        }
    }

    private func closeTransport() {
        closeTimer?.cancel()
        closeTimer = nil
        guard !transportClosed else { return }
        transportClosed = true
        outgoing.removeAll()
        transport?.close()
    }
}
