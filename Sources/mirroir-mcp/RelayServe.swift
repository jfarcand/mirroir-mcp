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
// ABOUTME: The relay half of `serve --relay`: holds the tunnel while serve runs in public mode, and logs what the tunnel does.
// ABOUTME: Streams go to the public listener on loopback, so TLS and OAuth are those of public mode; ACME validators to the responder.

import Foundation
import HelperLib
import os

/// Holds this Mac's relay tunnel for as long as serve runs.
final class RelayServe: Sendable {

    /// The relay part of a `serve` command line.
    struct Options: Equatable {
        /// A CA file for the relay's certificate that overrides the one given at enrolment.
        let caFile: String?
        /// How serve obtains the hostname's certificate by ACME, when the user agreed to the
        /// authority's terms; nil leaves the certificate files to the user.
        var certificate: ACMECertificateManager.Options?
    }

    /// Why `serve --relay` refuses to start. Each description names the fix.
    enum SetupError: LocalizedError, Equatable {
        case notEnrolled
        case noDeviceKey
        case hostMismatch(publicHost: String, deviceHostname: String)

        var errorDescription: String? {
            switch self {
            case .notEnrolled:
                return "This Mac is not enrolled with a relay. Run `mirroir-mcp relay enroll` first."
            case .noDeviceKey:
                return "The device key this Mac enrolled with is not in \(RelayEnrolmentStore.defaultDirectory). "
                    + "Run `mirroir-mcp relay enroll` again."
            case .hostMismatch(let publicHost, let deviceHostname):
                return "The relay sends clients of \(deviceHostname) to this Mac, but the public URL names "
                    + "\(publicHost). Use --public-url https://\(deviceHostname), with a certificate for that name."
            }
        }
    }

    /// Everything checked before any listener binds.
    struct Prepared: Sendable {
        let endpoint: RelayEndpoint
        let enrolment: RelayEnrolment
        let key: any RelayDeviceKey
        let dialer: any RelayTransportDialing
    }

    /// Longest the exiting process waits for the tunnel's GOAWAY to leave.
    static let exitTimeout: TimeInterval = 2

    /// The tunnel the exiting process closes.
    private static let atExit = OSAllocatedUnfairLock<RelayServe?>(initialState: nil)

    private let client: RelayTunnelClient
    /// Signalled when the client reports that it stopped.
    private let stopped: DispatchSemaphore
    /// The line recorded when the tunnel stops because serve halted it, in place of a plain shutdown.
    private let haltLine: OSAllocatedUnfairLock<String?>

    private init(client: RelayTunnelClient, stopped: DispatchSemaphore, haltLine: OSAllocatedUnfairLock<String?>) {
        self.client = client
        self.stopped = stopped
        self.haltLine = haltLine
    }

    /// Check what the tunnel needs: an enrolment whose hostname is the public
    /// URL's host, the device key, and a readable CA file when one is named.
    ///
    /// - Throws: `SetupError`, or the enrolment file's, the key store's or the CA file's error.
    static func prepare(_ options: Options, publicHost: String,
                        directory: String = RelayEnrolmentStore.defaultDirectory,
                        keyStore: any RelayDeviceKeyStoring = RelayDeviceKeyStore()) throws -> Prepared {
        guard let enrolment = try RelayEnrolmentStore.load(from: directory) else { throw SetupError.notEnrolled }
        guard enrolment.deviceHostname == publicHost else {
            throw SetupError.hostMismatch(publicHost: publicHost, deviceHostname: enrolment.deviceHostname)
        }
        guard let key = try keyStore.enrolledKey(thumbprint: enrolment.keyThumbprint) else {
            throw SetupError.noDeviceKey
        }
        if !key.isInSecureEnclave {
            // A key an older version made in a file still works: serve goes on and says once how to replace it.
            let line = keyStore.keyReplacementAdvice(relayURL: enrolment.relayURL)
            DebugLog.persist("relay", line)
            fputs(line + "\n", stderr)
        }
        let dialer = try RelayWebSocketDialer(trustedCAFile: options.caFile ?? enrolment.trustedCAFile)
        return Prepared(endpoint: try RelayEndpoint(enrolment.relayURL), enrolment: enrolment, key: key,
                        dialer: dialer)
    }

    /// Start the tunnel. Each stream goes where its ClientHello says: a TLS-ALPN-01
    /// validator to the challenge responder while an authorization is pending, every
    /// other stream to the public listener on loopback (refused until it is bound).
    ///
    /// - Parameters:
    ///   - routes: The loopback ports of the public listener and of the challenge responder.
    ///   - relayed: Shared with the public listener. Each stream then
    ///     starts with a PROXY header naming its client, which the listener
    ///     accepts from the connections announced there and from no other.
    ///   - onTunnel: Told `true` when the tunnel is up for the enrolled hostname, `false` when it is not.
    ///   - notifier: Tells the person at the Mac at once when another machine took the tunnel.
    static func start(_ prepared: Prepared, routes: RelayStreamRoutes, relayed: RelayedPeers? = nil,
                      directory: String = RelayEnrolmentStore.defaultDirectory,
                      notifier: any UserNotifying = OsascriptNotifier(),
                      onTunnel: (@Sendable (Bool) -> Void)? = nil) -> RelayServe {
        let setup = RelayTunnelSetup(
            endpoint: prepared.endpoint, key: prepared.key,
            dependencies: .init(dialer: prepared.dialer,
                                localTarget: RelayALPNRoutingTarget(routes: routes, relayed: relayed),
                                scheduler: RelaySystemScheduler()),
            proxyHeader: relayed != nil, random: { TimeInterval.random(in: $0) })
        let expected = prepared.enrolment.deviceHostname
        let stopped = DispatchSemaphore(value: 0)
        let haltLine = OSAllocatedUnfairLock<String?>(initialState: nil)
        let client = RelayTunnelClient(setup: setup) { status in
            var line = describe(status, relay: prepared.endpoint.url, expectedHostname: expected)
            if case .stopped = status, let halted = haltLine.withLock({ $0 }) { line = halted }
            DebugLog.persist("relay", line)
            record(status, line: line, in: directory)
            if let alarm = alarm(for: status, relay: prepared.endpoint.url) {
                notifier.notify(title: alarm.title, message: alarm.message)
            }
            if case .ready(let ready) = status {
                onTunnel?(ready.deviceHostname == expected)
            } else {
                onTunnel?(false)
            }
            if case .stopped = status { stopped.signal() }
        }
        client.start()
        return RelayServe(client: client, stopped: stopped, haltLine: haltLine)
    }

    /// Close the tunnel for good, with `line` as the reason `relay status` and doctor show.
    ///
    /// - Returns: Whether the tunnel had stopped when the wait ended.
    @discardableResult
    func halt(line: String, waitingUpTo timeout: TimeInterval = RelayServe.exitTimeout) -> Bool {
        // The tunnel's last status logs and records it.
        haltLine.withLock { $0 = line }
        // Closed here already: the exiting process has nothing left to wait for.
        Self.atExit.withLock { if $0 === self { $0 = nil } }
        return stop(waitingUpTo: timeout)
    }

    /// Record that serve keeps the tunnel down, for `line`, where `relay status` and doctor read it.
    static func recordHeldOff(line: String, in directory: String = RelayEnrolmentStore.defaultDirectory) {
        DebugLog.persist("relay", line)
        save(RelayTunnelState(phase: .stopped, detail: line, at: Date(),
                              pid: ProcessInfo.processInfo.processIdentifier), in: directory)
    }

    /// The notification a tunnel status calls for: one when another machine took the tunnel
    /// with this Mac's device key, which may have been stolen; none for every other status.
    static func alarm(for status: RelayTunnelClient.Status, relay: String) -> (title: String, message: String)? {
        guard case .stopped(.replaced) = status else { return nil }
        return (title: "Another machine took this Mac's relay tunnel",
                message: "It attached to \(relay) with this Mac's device key, and this Mac stopped. "
                    + "If it was not you, revoke this Mac on the relay's Devices page and enrol again "
                    + "with `mirroir-mcp relay enroll --new-key`.")
    }

    /// Keep the tunnel's last state where `relay status` and doctor read it.
    private static func record(_ status: RelayTunnelClient.Status, line: String, in directory: String) {
        save(RelayTunnelState(phase: RelayTunnelState.phase(of: status), detail: line, at: Date(),
                              pid: ProcessInfo.processInfo.processIdentifier), in: directory)
    }

    private static func save(_ state: RelayTunnelState, in directory: String) {
        do {
            try state.save(to: directory)
        } catch {
            DebugLog.persist("relay", "the tunnel state could not be recorded: \(error.localizedDescription)")
        }
    }

    /// Send GOAWAY and close the tunnel, waiting at most `timeout` seconds for it.
    ///
    /// - Returns: Whether the tunnel had stopped when the wait ended.
    @discardableResult
    func stop(waitingUpTo timeout: TimeInterval) -> Bool {
        client.stop()
        return stopped.wait(timeout: .now() + timeout) == .success
    }

    /// Close this tunnel when the process exits, so the relay learns at once
    /// that this Mac is gone. `exit()` runs it, also after a termination signal.
    func stopAtExit() {
        Self.atExit.withLock { $0 = self }
        atexit {
            RelayServe.atExit.withLock { $0 }?.stop(waitingUpTo: RelayServe.exitTimeout)
        }
    }

    /// One log line for a tunnel status. It names hosts, delays and error codes only.
    static func describe(_ status: RelayTunnelClient.Status, relay: String, expectedHostname: String) -> String {
        switch status {
        case .connecting:
            return "connecting to \(relay)"
        case .ready(let ready) where ready.deviceHostname != expectedHostname:
            return "tunnel up, but the relay names this Mac \(ready.deviceHostname), not \(expectedHostname): "
                + "its clients are refused until `mirroir-mcp relay enroll` is run again"
        case .ready(let ready):
            return "tunnel up: https://\(ready.deviceHostname) reaches this Mac "
                + "(at most \(ready.maxStreams) connections at once)"
        case .waiting(let delay, let end):
            return "tunnel down (\(describe(end))); next attempt in \(String(format: "%.1f", delay)) s"
        case .certificateBackOff(let detail):
            return "tunnel down, certificate back-off: the relay's certificate did not validate (\(detail))"
                + certificateBackOffAttempts
        case .certificateBackOffEnded:
            return "certificate back-off over"
        case .stopped(let reason):
            return "tunnel stopped and will not reconnect: \(reason.explanation)"
        }
    }

    /// The end of the certificate back-off line: what a running serve does about the certificate.
    /// It holds only while that serve runs, so a report read after it is gone leaves it out.
    static var certificateBackOffAttempts: String {
        let delays = RelayReconnectPolicy.certificateBackOffDelays
        return "; nothing is sent to it, and an attempt is made every \(Int(delays.lowerBound)) to "
            + "\(Int(delays.upperBound)) s until it validates"
    }

    /// How a tunnel or a dial ended, in words for the log and for a command's error.
    static func describe(_ end: RelayTunnelEnd) -> String {
        switch end {
        case .relayGoaway(let code): return "the relay closed it: \(RelayErrorCode(wire: code).name)"
        case .localGoaway(let code): return "closed here: \(code.name)"
        case .keyFailed: return "the device key could not sign"
        case .transport(.lost): return "connection lost"
        case .transport(.connectFailed(let detail)): return "could not connect: \(detail)"
        case .transport(.certificateInvalid(let detail)): return "certificate refused: \(detail)"
        case .transport(.httpStatus(let status)): return "the relay answered HTTP \(status)"
        case .transport(.subprotocolMissing): return "the relay did not select the tunnel protocol"
        }
    }
}
