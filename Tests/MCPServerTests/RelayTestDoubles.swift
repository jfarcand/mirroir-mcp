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
// ABOUTME: Fakes of the relay tunnel's boundaries for driver tests: a scripted relay transport, a local target and a manual clock.
// ABOUTME: Fakes, because a test must control time and the peer's exact frames to reproduce a GOAWAY, a lost READY or a backoff.

import Foundation
import XCTest
@testable import mirroir_mcp

/// A clock that moves only when the test says so, and timers the test fires.
final class ManualScheduler: RelayScheduling, @unchecked Sendable {
    // @unchecked Sendable: every property is guarded by `lock`.
    private final class Entry: RelayScheduled, @unchecked Sendable {
        let delay: TimeInterval
        let work: @Sendable () -> Void
        private let lock = NSLock()
        private var cancelledFlag = false
        var isCancelled: Bool { lock.withLock { cancelledFlag } }
        init(delay: TimeInterval, work: @escaping @Sendable () -> Void) {
            self.delay = delay
            self.work = work
        }
        func cancel() { lock.withLock { cancelledFlag = true } }
    }

    private let lock = NSLock()
    private var time: TimeInterval = 5_000
    private var oneShots: [Entry] = []
    private var repeats: [Entry] = []
    /// When true, a one-shot runs as soon as it is scheduled.
    private let immediate: Bool

    init(immediate: Bool = false) {
        self.immediate = immediate
    }

    func now() -> TimeInterval { lock.withLock { time } }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { time += seconds }
    }

    func schedule(after delay: TimeInterval, _ work: @escaping @Sendable () -> Void) -> any RelayScheduled {
        let entry = Entry(delay: delay, work: work)
        lock.withLock { oneShots.append(entry) }
        if immediate { work() }
        return entry
    }

    func repeating(every interval: TimeInterval, _ work: @escaping @Sendable () -> Void) -> any RelayScheduled {
        let entry = Entry(delay: interval, work: work)
        lock.withLock { repeats.append(entry) }
        return entry
    }

    /// The delays of every one-shot scheduled so far, in order.
    var delays: [TimeInterval] { lock.withLock { oneShots.map(\.delay) } }

    /// Run the one-shots still pending whose delay is `delay`.
    func fire(delay: TimeInterval) {
        let due = lock.withLock { oneShots.filter { $0.delay == delay && !$0.isCancelled } }
        lock.withLock { oneShots.removeAll { entry in due.contains { $0 === entry } } }
        due.forEach { $0.work() }
    }

    /// Run every live repeating timer once.
    func tick() {
        lock.withLock { repeats.filter { !$0.isCancelled } }.forEach { $0.work() }
    }
}

/// One fake WebSocket connection: records what the connector sends, and
/// lets the test deliver what the relay would.
final class FakeRelayTransport: RelayTransport, @unchecked Sendable {
    // @unchecked Sendable: every property is guarded by `lock`.
    private let lock = NSLock()
    private let onEvent: @Sendable (RelayTransportEvent) -> Void
    private var frames: [RelayTunnelFrame] = []
    private var closedFlag = false
    private var heldCompletions: [@Sendable (Bool) -> Void] = []
    private var holding = false
    /// Called with each frame the connector sends, after it is recorded.
    var onFrame: (@Sendable (RelayTunnelFrame, FakeRelayTransport) -> Void)?

    init(onEvent: @escaping @Sendable (RelayTransportEvent) -> Void) {
        self.onEvent = onEvent
    }

    var sent: [RelayTunnelFrame] { lock.withLock { frames } }
    var isClosed: Bool { lock.withLock { closedFlag } }

    /// While held, a send does not complete, as with a peer that stopped reading.
    func holdSends(_ hold: Bool) {
        let release = lock.withLock { () -> [@Sendable (Bool) -> Void] in
            holding = hold
            guard !hold else { return [] }
            defer { heldCompletions = [] }
            return heldCompletions
        }
        release.forEach { $0(true) }
    }

    func send(_ message: [UInt8], completion: @escaping @Sendable (Bool) -> Void) {
        guard let frame = try? RelayTunnelCodec.decode(message) else {
            XCTFail("the connector sent bytes that are not a frame")
            return completion(false)
        }
        let held = lock.withLock { () -> Bool in
            frames.append(frame)
            if holding { heldCompletions.append(completion) }
            return holding
        }
        if !held { completion(true) }
        onFrame?(frame, self)
    }

    func close() {
        lock.withLock { closedFlag = true }
    }

    /// The relay sends `frame`.
    func deliver(_ frame: RelayTunnelFrame) {
        guard let message = try? RelayTunnelCodec.encode(frame) else {
            return XCTFail("the test relay sent a frame the codec refuses")
        }
        onEvent(.binary(message))
    }

    func deliver(_ event: RelayTransportEvent) {
        onEvent(event)
    }
}

/// Hands out fake transports and remembers them in dial order.
final class FakeRelayDialer: RelayTransportDialing, @unchecked Sendable {
    // @unchecked Sendable: every property is guarded by `lock`.
    private let lock = NSLock()
    private var dialled: [FakeRelayTransport] = []
    /// Called with each new transport and its dial index, before any event.
    var onDial: (@Sendable (FakeRelayTransport, Int) -> Void)?

    var transports: [FakeRelayTransport] { lock.withLock { dialled } }

    func dial(_ endpoint: RelayEndpoint, onEvent: @escaping @Sendable (RelayTransportEvent) -> Void) -> any RelayTransport {
        let transport = FakeRelayTransport(onEvent: onEvent)
        let index = lock.withLock { () -> Int in
            dialled.append(transport)
            return dialled.count - 1
        }
        onDial?(transport, index)
        return transport
    }
}

/// One fake local connection: records what the tunnel asks of it.
final class FakeLocalConnection: LocalTargetConnection, @unchecked Sendable {
    // @unchecked Sendable: every property is guarded by `lock`.
    enum Call: Equatable {
        case read(Int)
        case write([UInt8])
        case shutdownWrite
        case close(graceful: Bool)
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    let preface: [UInt8]
    let onEvent: @Sendable (LocalTargetEvent) -> Void

    init(preface: [UInt8], onEvent: @escaping @Sendable (LocalTargetEvent) -> Void) {
        self.preface = preface
        self.onEvent = onEvent
    }

    var calls: [Call] { lock.withLock { recorded } }
    private func record(_ call: Call) { lock.withLock { recorded.append(call) } }

    func read(max: Int) { record(.read(max)) }
    func write(_ bytes: [UInt8]) { record(.write(bytes)) }
    func shutdownWrite() { record(.shutdownWrite) }
    func close(graceful: Bool) { record(.close(graceful: graceful)) }
}

final class FakeLocalTarget: LocalTargetDialing, @unchecked Sendable {
    // @unchecked Sendable: `made` is guarded by `lock`.
    private let lock = NSLock()
    private var made: [FakeLocalConnection] = []

    var connections: [FakeLocalConnection] { lock.withLock { made } }

    func connect(preface: [UInt8], onEvent: @escaping @Sendable (LocalTargetEvent) -> Void) -> any LocalTargetConnection {
        let connection = FakeLocalConnection(preface: preface, onEvent: onEvent)
        lock.withLock { made.append(connection) }
        return connection
    }
}

/// Collects values from callbacks on other queues.
final class Collected<Value: Sendable>: @unchecked Sendable {
    // @unchecked Sendable: `stored` is guarded by `lock`.
    private let lock = NSLock()
    private var stored: [Value] = []
    var values: [Value] { lock.withLock { stored } }
    func add(_ value: Value) { lock.withLock { stored.append(value) } }
    func removeAll() { lock.withLock { stored = [] } }
}

/// Sends each dial to the relay the test names. A decorator of the real dialer, because a
/// relay whose certificate is replaced while a connector runs cannot be played by one listener.
final class RedirectingDialer: RelayTransportDialing, @unchecked Sendable {
    // @unchecked Sendable: `target` is guarded by `lock`.
    private let dialer: any RelayTransportDialing
    private let lock = NSLock()
    private var target: RelayEndpoint?

    init(_ dialer: any RelayTransportDialing) {
        self.dialer = dialer
    }

    /// Every later dial goes to `endpoint`, whatever endpoint the connector names.
    func redirect(to endpoint: RelayEndpoint) {
        lock.withLock { target = endpoint }
    }

    func dial(_ endpoint: RelayEndpoint, onEvent: @escaping @Sendable (RelayTransportEvent) -> Void) -> any RelayTransport {
        dialer.dial(lock.withLock { target } ?? endpoint, onEvent: onEvent)
    }
}

/// The system's time, except that a one-shot of `heldFrom` seconds or more waits for the test
/// to fire it. A decorator, because a test over real sockets needs real timers for the dial
/// and cannot sleep through a wait of minutes.
final class HoldingScheduler: RelayScheduling, @unchecked Sendable {
    // @unchecked Sendable: `entries` is guarded by `lock`.
    private final class Entry: RelayScheduled, @unchecked Sendable {
        let delay: TimeInterval
        let work: @Sendable () -> Void
        private let lock = NSLock()
        private var done = false
        init(delay: TimeInterval, work: @escaping @Sendable () -> Void) {
            self.delay = delay
            self.work = work
        }
        func cancel() { lock.withLock { done = true } }
        /// True once: for the caller that may run the work.
        func claim() -> Bool {
            lock.withLock {
                defer { done = true }
                return !done
            }
        }
    }

    private let system = RelaySystemScheduler()
    private let heldFrom: TimeInterval
    private let lock = NSLock()
    private var entries: [Entry] = []

    init(heldFrom: TimeInterval) {
        self.heldFrom = heldFrom
    }

    /// The delays of every held one-shot so far, in order.
    var held: [TimeInterval] { lock.withLock { entries.map(\.delay) } }

    /// Run the held one-shots that have neither run nor been cancelled.
    func fireHeld() {
        lock.withLock { entries }.filter { $0.claim() }.forEach { $0.work() }
    }

    func now() -> TimeInterval { system.now() }

    func schedule(after delay: TimeInterval, _ work: @escaping @Sendable () -> Void) -> any RelayScheduled {
        guard delay >= heldFrom else { return system.schedule(after: delay, work) }
        let entry = Entry(delay: delay, work: work)
        lock.withLock { entries.append(entry) }
        return entry
    }

    func repeating(every interval: TimeInterval, _ work: @escaping @Sendable () -> Void) -> any RelayScheduled {
        system.repeating(every: interval, work)
    }
}
