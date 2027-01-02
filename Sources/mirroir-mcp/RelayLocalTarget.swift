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
// ABOUTME: The relay tunnel's local target: one loopback TCP connection per stream, to the port serve's public listener is bound to.
// ABOUTME: Also the tunnel's system clock. The stream's bytes are the client's own TLS and pass through untouched.

import Foundation
import Network

/// Connects streams to a TCP port on `127.0.0.1`.
struct LoopbackLocalTarget: LocalTargetDialing {

    /// The port serve's public listener is bound to.
    let port: UInt16
    /// Seconds a closing socket has to take the bytes still owed to it.
    var drainTimeout: TimeInterval = RelayTunnelLimits.drainTimeout
    /// Where each connection is announced before its PROXY header is
    /// written, so the public listener accepts the header; nil when the
    /// tunnel writes none.
    var relayed: RelayedPeers?

    func connect(preface: [UInt8], onEvent: @escaping @Sendable (LocalTargetEvent) -> Void) -> any LocalTargetConnection {
        let connection = LoopbackLocalConnection(port: port, preface: preface, drainTimeout: drainTimeout,
                                                 relayed: relayed, onEvent: onEvent)
        connection.start()
        return connection
    }
}

/// One TCP connection to the local target.
final class LoopbackLocalConnection: LocalTargetConnection, @unchecked Sendable {
    // @unchecked Sendable: mutable state is touched on `queue` only.

    private let connection: NWConnection
    private let preface: [UInt8]
    private let drainTimeout: TimeInterval
    private let relayed: RelayedPeers?
    /// The source announced to `relayed`, to take back when the connection ends.
    private var announced: RelayedPeers.Source?
    private let onEvent: @Sendable (LocalTargetEvent) -> Void
    private let queue = DispatchQueue(label: "mirroir.relay.local")
    private var established = false
    private var finished = false
    /// The peer's FIN arrived with the last bytes; the next read reports it.
    private var endPending = false
    private var writeHalfClosed = false
    /// The last bytes and the FIN of a graceful close are out.
    private var drained = false

    init(port: UInt16, preface: [UInt8], drainTimeout: TimeInterval, relayed: RelayedPeers?,
         onEvent: @escaping @Sendable (LocalTargetEvent) -> Void) {
        let endpointPort = NWEndpoint.Port(rawValue: port) ?? .https
        connection = NWConnection(host: NWEndpoint.Host(LoopbackListener.host), port: endpointPort, using: .tcp)
        self.preface = preface
        self.drainTimeout = drainTimeout
        self.relayed = relayed
        self.onEvent = onEvent
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                guard !self.established, !self.finished else { return }
                self.established = true
                if !self.preface.isEmpty {
                    // The listener takes the header only from a source announced first.
                    if let relayed = self.relayed {
                        guard let source = RelayedPeers.Source(self.connection.currentPath?.localEndpoint) else {
                            return self.fail()
                        }
                        // A request the listener authenticates on this connection reaches the stream.
                        relayed.announce(source, onAuthenticated: { [weak self] in self?.reportAuthenticated() },
                                         onAbort: { [weak self, queue = self.queue, onEvent = self.onEvent] in
                                             // Said even once this connection is over: the tunnel can still hold its bytes.
                                             queue.async {
                                                 self?.drop()
                                                 onEvent(.aborted)
                                             }
                                         })
                        self.announced = source
                    }
                    // Like every callback of the connection, this one runs on `queue`.
                    self.connection.send(content: Data(self.preface), completion: .contentProcessed { [weak self] error in
                        if error != nil { self?.fail() }
                    })
                }
                self.onEvent(.connected)
            case .waiting, .failed:
                // A refused loopback connection waits for a path that will not come.
                self.fail()
            case .cancelled:
                if let source = self.announced { self.relayed?.forget(source) }
            case .setup, .preparing:
                break
            @unknown default:
                break
            }
        }
        connection.start(queue: queue)
    }

    /// The public listener admitted a request on this connection with a valid
    /// access token. Called on the listener's queue; reported on `queue`.
    private func reportAuthenticated() {
        queue.async { [self] in
            guard !finished else { return }
            onEvent(.authenticated)
        }
    }

    /// Drop the connection and report nothing more of it.
    private func drop() {
        guard !finished else { return }
        finished = true
        connection.forceCancel()
    }

    /// Report the failure once and drop the connection.
    private func fail() {
        guard !finished else { return }
        finished = true
        connection.forceCancel()
        onEvent(established ? .failed : .connectFailed)
    }

    func read(max: Int) {
        queue.async { [self] in
            guard !finished else { return }
            if endPending {
                endPending = false
                return onEvent(.end)
            }
            connection.receive(minimumIncompleteLength: 1, maximumLength: max) { [weak self] data, _, isComplete, error in
                guard let self, !self.finished else { return }
                if let data, !data.isEmpty {
                    self.endPending = isComplete
                    self.onEvent(.bytes(Array(data)))
                } else if isComplete {
                    self.onEvent(.end)
                } else if error != nil {
                    self.fail()
                }
            }
        }
    }

    func write(_ bytes: [UInt8]) {
        queue.async { [self] in
            guard !finished else { return }
            connection.send(content: Data(bytes), completion: .contentProcessed { [weak self] error in
                guard let self, !self.finished else { return }
                if error == nil {
                    self.onEvent(.wrote(bytes.count))
                } else {
                    self.fail()
                }
            })
        }
    }

    func shutdownWrite() {
        queue.async { [self] in
            guard !finished else { return }
            sendFinal(then: nil)
        }
    }

    func close(graceful: Bool) {
        queue.async { [self] in
            guard !finished else { return }
            finished = true
            guard graceful else { return connection.forceCancel() }
            // The connection is held until its last bytes and its FIN are out,
            // or until the drain time is over for a peer that stopped reading.
            queue.asyncAfter(deadline: .now() + drainTimeout) { [self] in
                if !drained { connection.forceCancel() }
            }
            sendFinal { [self] in
                drained = true
                connection.cancel()
            }
        }
    }

    /// Send FIN after every earlier write, once.
    private func sendFinal(then completion: (@Sendable () -> Void)?) {
        guard !writeHalfClosed else {
            completion?()
            return
        }
        writeHalfClosed = true
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in completion?() })
    }
}

/// The system's monotonic clock and its timers.
struct RelaySystemScheduler: RelayScheduling {

    private final class Timer: RelayScheduled, @unchecked Sendable {
        // @unchecked Sendable: a dispatch source is safe to cancel from any thread.
        let source: DispatchSourceTimer
        init(_ source: DispatchSourceTimer) { self.source = source }
        func cancel() { source.cancel() }
    }

    private static let queue = DispatchQueue(label: "mirroir.relay.timers")

    func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    func schedule(after delay: TimeInterval, _ work: @escaping @Sendable () -> Void) -> any RelayScheduled {
        let source = DispatchSource.makeTimerSource(queue: Self.queue)
        source.schedule(deadline: .now() + delay)
        source.setEventHandler(handler: work)
        source.resume()
        return Timer(source)
    }

    func repeating(every interval: TimeInterval, _ work: @escaping @Sendable () -> Void) -> any RelayScheduled {
        let source = DispatchSource.makeTimerSource(queue: Self.queue)
        source.schedule(deadline: .now() + interval, repeating: interval)
        source.setEventHandler(handler: work)
        source.resume()
        return Timer(source)
    }
}

extension RelayScheduling {
    /// Block the calling thread for `delay` seconds of this clock. Never call it on a
    /// queue the timers run on.
    func wait(_ delay: TimeInterval) {
        let elapsed = DispatchSemaphore(value: 0)
        // Held until it has run: a timer nobody holds is called off, and the wait would never end.
        let timer = schedule(after: delay) { elapsed.signal() }
        withExtendedLifetime(timer) { elapsed.wait() }
    }
}
