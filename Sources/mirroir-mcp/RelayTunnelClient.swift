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
// ABOUTME: Keeps a relay tunnel up for as long as serve runs: one tunnel at a time, and the protocol's reconnect rules between them.
// ABOUTME: Also runs an enrolment, whose ENROL and ATTACH attempts follow RelayEnrolmentPlan.

import Foundation
import HelperLib

/// What every tunnel attempt of a connector shares.
struct RelayTunnelSetup: Sendable {
    let endpoint: RelayEndpoint
    let key: any RelayDeviceKey
    let dependencies: RelayTunnelConnection.Dependencies
    /// Whether local connections start with a PROXY protocol v2 header.
    let proxyHeader: Bool
    /// A uniform draw from the range it is given. Two connectors must not share a seed.
    let random: @Sendable (ClosedRange<TimeInterval>) -> TimeInterval

    func config(enrolmentToken: [UInt8]?) -> RelayTunnelSession.Config {
        RelayTunnelSession.Config(relayHostname: endpoint.host, enrolmentToken: enrolmentToken,
                                  agent: RelayEndpoint.agent, proxyHeader: proxyHeader)
    }
}

/// The tunnel of an enrolled device, reconnected until it is stopped.
final class RelayTunnelClient: @unchecked Sendable {
    // @unchecked Sendable: every mutable property is touched on `queue` only.

    /// What the client is doing, for the log and for tests.
    enum Status: Equatable, Sendable {
        case connecting
        case ready(RelayTunnelFrame.Ready)
        /// The tunnel ended; the next attempt starts after `delay` seconds.
        case waiting(delay: TimeInterval, after: RelayTunnelEnd)
        /// The relay's certificate did not validate. Reported once, at the first such
        /// attempt; the attempts that follow report nothing until `certificateBackOffEnded`.
        case certificateBackOff(detail: String)
        /// The certificate back-off is over: an attempt got past the certificate, or the
        /// client was stopped. The status of what happened instead follows.
        case certificateBackOffEnded
        /// No further attempt until the operator acts.
        case stopped(RelayReconnectPolicy.StopReason)
    }

    private let setup: RelayTunnelSetup
    private let onStatus: @Sendable (Status) -> Void
    private let queue = DispatchQueue(label: "mirroir.relay.tunnel")
    private var backoff = RelayReconnectPolicy.Backoff()
    private var connection: RelayTunnelConnection?
    private var pending: (any RelayScheduled)?
    private var stopped = false
    /// Whether the last attempt ended on the relay's certificate.
    private var inCertificateBackOff = false

    /// - Parameter onStatus: Called on the client's queue at every change.
    init(setup: RelayTunnelSetup, onStatus: @escaping @Sendable (Status) -> Void) {
        self.setup = setup
        self.onStatus = onStatus
    }

    /// Start the first tunnel.
    func start() {
        queue.async { [self] in connect() }
    }

    /// Shut the live tunnel down and make no further attempt.
    func stop() {
        queue.async { [self] in
            stopped = true
            pending?.cancel()
            pending = nil
            guard let connection else {
                leaveCertificateBackOff()
                return onStatus(.stopped(.shutdown))
            }
            connection.shutdown()
        }
    }

    /// Run `work` after everything already queued; tests wait on it.
    func afterPending(_ work: @escaping @Sendable () -> Void) {
        queue.async(execute: work)
    }

    private func connect() {
        guard !stopped else { return }
        if !inCertificateBackOff { onStatus(.connecting) }
        let connection = RelayTunnelConnection(
            endpoint: setup.endpoint, config: setup.config(enrolmentToken: nil), key: setup.key,
            dependencies: setup.dependencies, queue: queue,
            onReady: { [weak self] ready in
                self?.leaveCertificateBackOff()
                self?.onStatus(.ready(ready))
            },
            onEnd: { [weak self] result in self?.ended(result) })
        self.connection = connection
        connection.start()
    }

    private func ended(_ result: RelayTunnelConnection.Result) {
        connection = nil
        guard !stopped else {
            leaveCertificateBackOff()
            return onStatus(.stopped(.shutdown))
        }
        switch RelayReconnectPolicy.decide(after: result.end, readyFor: result.readyFor, backoff: &backoff,
                                           random: setup.random) {
        case .stop(let reason):
            leaveCertificateBackOff()
            stopped = true
            onStatus(.stopped(reason))
        case .reconnect(let delay):
            leaveCertificateBackOff()
            onStatus(.waiting(delay: delay, after: result.end))
            reconnect(after: delay)
        case .certificateBackOff(let delay, let detail):
            if !inCertificateBackOff {
                inCertificateBackOff = true
                onStatus(.certificateBackOff(detail: detail))
            }
            reconnect(after: delay)
        }
    }

    private func reconnect(after delay: TimeInterval) {
        pending = setup.dependencies.scheduler.schedule(after: delay) { [weak self] in
            self?.queue.async { self?.connect() }
        }
    }

    /// Report the end of the certificate back-off, once, when the client is in it.
    private func leaveCertificateBackOff() {
        guard inCertificateBackOff else { return }
        inCertificateBackOff = false
        onStatus(.certificateBackOffEnded)
    }
}

/// Enrols this Mac's device key with a relay.
enum RelayEnroller {

    /// Tunnel attempts one enrolment may make before it gives up.
    static let maxAttempts = 6

    /// Why an enrolment did not finish.
    enum Failure: LocalizedError, Equatable {
        case tokenRefused
        case stopped(RelayReconnectPolicy.StopReason)
        case gaveUp(RelayTunnelEnd)

        var errorDescription: String? {
            switch self {
            case .tokenRefused:
                return "The relay refused the enrolment token: it is unknown, expired or already used. "
                    + "Ask the relay's operator for a new one."
            case .stopped(let reason):
                return "The enrolment stopped: \(reason.explanation)."
            case .gaveUp(let end):
                return "The relay could not be reached after \(maxAttempts) attempts (last: \(RelayServe.describe(end)))."
            }
        }
    }

    /// Enrol with `token`, and return the READY that names this device.
    /// Blocks until the relay answers or the attempts run out; never call it
    /// on the queue the tunnel runs on.
    ///
    /// - Throws: `Failure`.
    static func enrol(token: [UInt8], setup: RelayTunnelSetup) throws -> RelayTunnelFrame.Ready {
        var step = RelayEnrolmentPlan.Step.enrol
        var backoff = RelayReconnectPolicy.Backoff()
        var last = RelayTunnelEnd.transport(.lost)
        for number in 1...maxAttempts {
            let outcome = attempt(step, token: token, setup: setup)
            switch RelayEnrolmentPlan.next(after: step, outcome: outcome) {
            case .enrolled(let ready):
                return ready
            case .tokenRefused:
                throw Failure.tokenRefused
            case .attempt(let next):
                step = next
            case .retry(let same, let end):
                step = same
                last = end
                switch RelayReconnectPolicy.decide(after: end, readyFor: nil, backoff: &backoff,
                                                   random: setup.random) {
                case .stop(let reason):
                    throw Failure.stopped(reason)
                case .certificateBackOff(_, let detail):
                    // A person watches an enrolment: the certificate error is theirs to read at once.
                    throw Failure.stopped(.certificateInvalid(detail))
                case .reconnect(let delay):
                    // Nothing follows the last attempt, so nothing is waited for after it.
                    if number < maxAttempts { wait(delay, on: setup.dependencies.scheduler) }
                }
            }
        }
        throw Failure.gaveUp(last)
    }

    /// One tunnel: to READY, then a planned shutdown; or to its end.
    private static func attempt(_ step: RelayEnrolmentPlan.Step, token: [UInt8],
                                setup: RelayTunnelSetup) -> RelayEnrolmentPlan.Outcome {
        let queue = DispatchQueue(label: "mirroir.relay.enrol")
        let done = DispatchSemaphore(value: 0)
        let outcome = OutcomeBox()
        let holder = ConnectionBox()
        let connection = RelayTunnelConnection(
            endpoint: setup.endpoint, config: setup.config(enrolmentToken: step == .enrol ? token : nil),
            key: setup.key, dependencies: setup.dependencies, queue: queue,
            onReady: { ready in
                outcome.set(.ready(ready))
                holder.connection?.shutdown()
            },
            onEnd: { result in
                outcome.set(.ended(result.end, authSent: result.authSent))
                done.signal()
            })
        holder.connection = connection
        connection.start()
        done.wait()
        holder.connection = nil
        return outcome.value ?? .ended(.transport(.lost), authSent: false)
    }

    private static func wait(_ delay: TimeInterval, on scheduler: any RelayScheduling) {
        let elapsed = DispatchSemaphore(value: 0)
        // Held until it has run: a timer nobody holds is called off, and the wait would never end.
        let timer = scheduler.schedule(after: delay) { elapsed.signal() }
        withExtendedLifetime(timer) { elapsed.wait() }
    }

    /// The first outcome of an attempt: READY wins over the end that follows it.
    private final class OutcomeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: RelayEnrolmentPlan.Outcome?

        var value: RelayEnrolmentPlan.Outcome? { lock.withLock { stored } }

        func set(_ outcome: RelayEnrolmentPlan.Outcome) {
            lock.withLock { if stored == nil { stored = outcome } }
        }
    }

    /// Lets the READY handler reach the connection it belongs to.
    private final class ConnectionBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: RelayTunnelConnection?

        var connection: RelayTunnelConnection? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }
}
