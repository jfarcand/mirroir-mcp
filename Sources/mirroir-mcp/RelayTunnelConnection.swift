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
// ABOUTME: Everything happens on one serial queue; outgoing frames wait in one bounded queue where a PONG goes ahead of DATA.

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
    /// Frames other than DATA and CLOSE held for a relay that is not reading them. When it
    /// is full a PING or a PONG is dropped, and any other frame ends the tunnel with
    /// GOAWAY(INTERNAL_ERROR): the relay has stopped reading, and the tunnel is not kept
    /// at the cost of this Mac's memory.
    static let controlQueueLimit = 1024
    /// DATA and CLOSE frames held for the relay before the local sockets stop being read:
    /// a read asked for while the queue is full waits until a frame has left.
    static let dataQueueLimit = 16

    /// The two kinds of frame the queue bounds apart.
    private enum Lane {
        case control
        case data
    }

    private struct Queued {
        let frame: RelayTunnelFrame
        let message: [UInt8]
        let lane: Lane
    }

    /// Whether a frame found the control queue full.
    private enum Overflow {
        case none
        /// The tunnel ends once the current input is handled.
        case pending
        /// The tunnel was told; only its GOAWAY is still queued.
        case reported
    }

    private let endpoint: RelayEndpoint
    private let dependencies: Dependencies
    private let queue: DispatchQueue
    private let onReady: @Sendable (RelayTunnelFrame.Ready) -> Void
    private let onEnd: @Sendable (Result) -> Void
    private var session: RelayTunnelSession
    private var transport: (any RelayTransport)?
    private var locals: [UInt32: any LocalTargetConnection] = [:]
    private var outgoing: [Queued] = []
    private var queuedControl = 0
    private var queuedData = 0
    /// Local reads held back while the DATA queue is full, in the order they were asked for.
    private var deferredReads: [(streamID: UInt32, max: Int)] = []
    private var overflow = Overflow.none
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
        if overflow == .pending {
            overflow = .reported
            DebugLog.persist("relay", "the relay stopped reading and its queue of control frames is full")
            clearQueue()
            feed(.sendQueueFull)
        }
    }

    private func perform(_ action: RelayTunnelSession.Action) {
        switch action {
        case .send(let frame):
            enqueue(frame)
        case .cut(let streamID, let live):
            let wasWaiting = dropQueued(of: streamID)
            if live || wasWaiting {
                enqueue(.reset(streamID: streamID, code: RelayErrorCode.cancelled.rawValue), first: true)
            }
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
            if queuedData >= Self.dataQueueLimit {
                deferredReads.append((streamID, max))
            } else {
                locals[streamID]?.read(max: max)
            }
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

    /// - Parameter first: Ahead of every frame not yet handed to the transport.
    private func enqueue(_ frame: RelayTunnelFrame, first: Bool = false) {
        guard let message = try? RelayTunnelCodec.encode(frame) else {
            DebugLog.persist("relay", "a \(frame.type) frame had no valid encoding and was not sent")
            return
        }
        let lane: Lane
        switch frame {
        case .data, .close: lane = .data
        default: lane = .control
        }
        // Credit returned while a WINDOW of the same stream still waits is added to it: a relay
        // that reads slowly under a heavy download gets one WINDOW per stream, never a queue of them.
        if case .window(let streamID, let increment) = frame, addToQueuedWindow(streamID, increment) { return }
        guard admits(frame, lane: lane) else { return }
        switch lane {
        case .control: queuedControl += 1
        case .data: queuedData += 1
        }
        // A PONG goes ahead of every frame not yet handed to the transport.
        if case .pong = frame {
            outgoing.insert(Queued(frame: frame, message: message, lane: lane), at: 0)
        } else {
            outgoing.insert(Queued(frame: frame, message: message, lane: lane), at: first ? 0 : outgoing.count)
        }
        pump()
    }

    /// Whether `frame` may join the queue. A GOAWAY is the last frame of a tunnel and is
    /// sent once, so it is never refused. Past the control bound a PING or a PONG is
    /// dropped, and any other frame marks the tunnel to end; after that nothing else joins.
    private func admits(_ frame: RelayTunnelFrame, lane: Lane) -> Bool {
        if case .goaway = frame { return true }
        guard overflow == .none else { return false }
        guard lane == .control, queuedControl >= Self.controlQueueLimit else { return true }
        switch frame {
        case .ping, .pong: break
        default: overflow = .pending
        }
        return false
    }

    /// Add `increment` to the WINDOW of `streamID` that waits in the queue, if one does.
    ///
    /// - Returns: false when no WINDOW of that stream waits, or the sum would not be a legal increment.
    private func addToQueuedWindow(_ streamID: UInt32, _ increment: UInt32) -> Bool {
        guard overflow == .none,
              let index = outgoing.firstIndex(where: {
                  if case .window(streamID, _) = $0.frame { return true }
                  return false
              }),
              case .window(_, let queued) = outgoing[index].frame,
              UInt64(queued) + UInt64(increment) <= UInt64(RelayTunnelLimits.maxWindowIncrement) else { return false }
        let merged = RelayTunnelFrame.window(streamID: streamID, increment: queued + increment)
        guard let message = try? RelayTunnelCodec.encode(merged) else { return false }
        outgoing[index] = Queued(frame: merged, message: message, lane: .control)
        return true
    }

    /// Drop the frames of `streamID` not yet handed to the transport, and its waiting read.
    /// Returns whether a frame was waiting.
    private func dropQueued(of streamID: UInt32) -> Bool {
        let before = outgoing.count
        deferredReads.removeAll { $0.streamID == streamID }
        outgoing.removeAll { $0.frame.streamID == streamID }
        queuedControl = outgoing.filter { $0.lane == .control }.count
        queuedData = outgoing.count - queuedControl
        let wasWaiting = outgoing.count < before
        resumeDeferredReads()
        return wasWaiting
    }

    /// Drop every frame not yet handed to the transport, and the reads waiting for room.
    private func clearQueue() {
        outgoing.removeAll()
        queuedControl = 0
        queuedData = 0
        deferredReads.removeAll()
    }

    /// Ask for the reads held back, once the DATA queue has room again.
    private func resumeDeferredReads() {
        guard queuedData < Self.dataQueueLimit, !deferredReads.isEmpty else { return }
        let reads = deferredReads
        deferredReads.removeAll()
        for read in reads { locals[read.streamID]?.read(max: read.max) }
    }

    private func pump() {
        guard !sending, !transportClosed else { return }
        guard !outgoing.isEmpty else {
            if closeWhenFlushed { closeTransport() }
            return
        }
        guard let transport else { return }
        sending = true
        let next = outgoing.removeFirst()
        switch next.lane {
        case .control: queuedControl -= 1
        case .data: queuedData -= 1
        }
        resumeDeferredReads()
        // Held strongly: the last frames of a tunnel that has ended must still leave, then the transport close.
        transport.send(next.message) { [self] _ in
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
        clearQueue()
        transport?.close()
    }
}
