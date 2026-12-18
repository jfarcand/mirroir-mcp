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
// ABOUTME: Doctor's check of the relay: whether this Mac is enrolled, its hostname, its device key, the tunnel's last state,
// ABOUTME: the certificate of the assigned hostname with its ACME renewal, and the certificate watch. Read-only: it never dials.

import Foundation
import HelperLib

/// Whether the relay tunnel is set up, as `mirroir-mcp doctor` shows it.
enum DoctorRelayCheck {

    static let name = "Relay"

    /// Check the live settings, the installed agent, the enrolment and the device key.
    static func run() -> DoctorCheck {
        verdict(enabled: EnvConfig.serveRelay || agentHoldsTunnel(plistPath: InstallAgentPaths.live.plist),
                directory: RelayEnrolmentStore.defaultDirectory, keyStore: RelayDeviceKeyStore(), now: Date())
    }

    /// The certificate of the assigned hostname and the watch of the public logs for it, for a Mac
    /// that is enrolled; nothing otherwise.
    static func certificateChecks(directory: String = RelayEnrolmentStore.defaultDirectory,
                                  certificatePath: String = EnvConfig.serveTLSCertificate,
                                  acmeDirectory: String = ACMEStore.defaultDirectory, now: Date = Date()) -> [DoctorCheck] {
        guard let enrolment = try? RelayEnrolmentStore.load(from: directory) else { return [] }
        let facts = RelayCertificateReport.facts(certificatePath: certificatePath, hostname: enrolment.deviceHostname,
                                                 stateDirectory: acmeDirectory, now: now)
        let watch = CertificateWatchState.load(from: directory)
            .flatMap { $0.hostname == enrolment.deviceHostname ? $0 : nil }
        return [RelayCertificateReport.check(facts, certificatePath: certificatePath,
                                             hostname: enrolment.deviceHostname, now: now),
                CertificateWatchReport.check(watch, hostname: enrolment.deviceHostname, now: now)]
    }

    /// Whether the installed LaunchAgent starts serve with `--relay`.
    static func agentHoldsTunnel(plistPath: String) -> Bool {
        DoctorViewerCheck.agentArguments(plistPath: plistPath)?.contains(InstallAgentCommand.relayFlag) ?? false
    }

    /// The check for a relay that serve uses (`enabled`) or not, with the enrolment in `directory`.
    static func verdict(enabled: Bool, directory: String, keyStore: any RelayDeviceKeyStoring,
                        now: Date) -> DoctorCheck {
        let enrolFix = "Run `mirroir-mcp relay enroll --relay <url>` to pair, or add --token-stdin with a token "
            + "from the relay's operator."
        let enrolment: RelayEnrolment?
        do {
            enrolment = try RelayEnrolmentStore.load(from: directory)
        } catch {
            return DoctorCheck(name: name, status: .failed,
                               detail: "the enrolment in \(directory) is unusable: \(error.localizedDescription)",
                               fixHint: enrolFix)
        }
        guard let enrolment else {
            guard keyStore.canCreateKeys else {
                return DoctorCheck(name: name, status: enabled ? .failed : .passed,
                                   detail: (enabled ? "" : "off: ") + SecureEnclaveKey.unavailableMessage, fixHint: nil)
            }
            guard enabled else {
                return DoctorCheck(name: name, status: .passed,
                                   detail: "off, not enrolled (`mirroir-mcp relay enroll`, then serve --relay)",
                                   fixHint: nil)
            }
            return DoctorCheck(name: name, status: .failed,
                               detail: "serve is set to hold a tunnel, but this Mac is not enrolled with a relay",
                               fixHint: enrolFix)
        }
        let enrolled = "enrolled with \(enrolment.relayURL) as \(enrolment.deviceHostname)"
        let newKeyFix = "Run `mirroir-mcp relay enroll --relay \(enrolment.relayURL) --new-key` to pair again, "
            + "or add --token-stdin with a new token from the relay's operator."
        let key: (any RelayDeviceKey)?
        do {
            key = try keyStore.existingKey(.active)
        } catch {
            return DoctorCheck(name: name, status: .failed,
                               detail: "\(enrolled), device key unusable: \(error.localizedDescription)",
                               fixHint: newKeyFix)
        }
        guard let key else {
            return DoctorCheck(name: name, status: .failed, detail: "\(enrolled), device key missing",
                               fixHint: newKeyFix)
        }
        guard RelayTunnelSignature.thumbprintText(of: key) == enrolment.keyThumbprint else {
            // A --new-key enrolment cut short leaves the enrolled key waiting; the next relay command moves it.
            return DoctorCheck(name: name, status: .failed,
                               detail: "\(enrolled), but the device key present is not the one that enrolled",
                               fixHint: "Run `mirroir-mcp relay status`, which finishes an enrolment cut short; "
                                   + "if it still says so, enrol again with --new-key.")
        }
        let place = key.isInSecureEnclave ? "Secure Enclave" : "private file"
        let check = tunnelCheck(summary: "\(enrolled), device key present (\(place))", enabled: enabled,
                                directory: directory, now: now)
        // A key an older version made in a file still works; pairing again makes one in the Secure Enclave.
        guard !key.isInSecureEnclave, check.status == .passed else { return check }
        return DoctorCheck(name: name, status: .warned, detail: check.detail,
                           fixHint: keyStore.keyReplacementAdvice(relayURL: enrolment.relayURL))
    }

    /// The check of an enrolled Mac with a usable key: what the tunnel's last report says.
    private static func tunnelCheck(summary: String, enabled: Bool, directory: String, now: Date) -> DoctorCheck {
        let state = RelayTunnelState.load(from: directory)
        // A serve started with --relay by hand is in no setting and no agent: its report says it runs.
        guard enabled || state?.writerIsAlive == true else {
            return DoctorCheck(name: name, status: .passed,
                               detail: "\(summary); serve does not use it (--relay turns it on)", fixHint: nil)
        }
        guard let state else {
            return DoctorCheck(name: name, status: .passed,
                               detail: "\(summary), tunnel: no report yet (serve --relay holds it)", fixHint: nil)
        }
        let detail = "\(summary), tunnel: \(state.summary(now: now))"
        switch state.phase {
        case .stopped:
            return DoctorCheck(name: name, status: .failed, detail: detail,
                               fixHint: "The tunnel stopped until you act; the line says why. Fix that, then "
                                   + "restart serve.")
        case .up where !state.writerIsAlive, .connecting where !state.writerIsAlive,
             .certificateBackOff where !state.writerIsAlive, .waiting:
            return DoctorCheck(name: name, status: .warned, detail: detail,
                               fixHint: "The tunnel is down. serve --relay reconnects by itself while it runs.")
        case .certificateBackOff:
            return DoctorCheck(name: name, status: .warned, detail: detail,
                               fixHint: "The relay's certificate does not validate. serve --relay keeps trying and "
                                   + "recovers by itself once it does; a relay with its own CA needs --relay-ca-file.")
        case .up, .connecting:
            return DoctorCheck(name: name, status: .passed, detail: detail, fixHint: nil)
        }
    }
}
