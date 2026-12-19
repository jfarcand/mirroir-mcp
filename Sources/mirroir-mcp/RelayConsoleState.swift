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
// ABOUTME: Builds the pieces of the relay terminal app's snapshot from what is on disk: enrolment, tunnel, certificate,
// ABOUTME: grants joined with their clients, and the waiting requests. Pure: every fact comes in as an argument.

import Foundation
import HelperLib

/// The snapshot's parts, each from the record that holds its facts.
enum RelayConsoleState {

    typealias Snapshot = RelayConsoleSnapshot

    /// Seconds in a day, for the certificate's days left.
    static let secondsPerDay: TimeInterval = 86_400
    /// How a grant's start is shown under Allowed.
    static let sinceFormat = "MMM d"
    static let momentFormat = "MMM d, HH:mm"

    /// The rail with `screen`'s step current. Confirm is part of Pair; the panel has no rail.
    static func rail(current screen: Snapshot.Screen) -> [Snapshot.RailStep] {
        let position: Int
        switch screen {
        case .checks: position = 0
        case .pair, .confirm: position = 1
        case .terms: position = 2
        case .start: position = 3
        case .connect: position = 4
        case .panel: return []
        }
        return RelayConsoleText.railLabels.enumerated().map { index, label in
            let status: Snapshot.StepStatus = index < position ? .done : index == position ? .current : .todo
            return Snapshot.RailStep(label: label, status: status)
        }
    }

    /// A doctor check as the screen shows it. A warning is a fact to read, not a step that blocks.
    static func check(_ doctor: DoctorCheck) -> Snapshot.Check {
        let status: Snapshot.Status
        switch doctor.status {
        case .passed: status = .ok
        case .failed: status = .fail
        case .warned: status = .info
        }
        return Snapshot.Check(name: doctor.name, status: status, detail: doctor.detail, fixHint: doctor.fixHint,
                              fixURL: doctor.fixURL)
    }

    /// What This Mac's step checks before pairing.
    struct MacFacts {
        let version: String
        let macOS: DoctorCheck
        /// Whether a device key can be made in the Secure Enclave.
        let canCreateKeys: Bool
        let channel: InstallChannel
        /// The hostname of the enrolment, when this Mac is enrolled.
        let enrolledHostname: String?
    }

    /// This Mac's checks. Only a failure stops the setup; the relay line is a fact.
    static func macChecks(_ facts: MacFacts) -> [Snapshot.Check] {
        var checks = [Snapshot.Check(name: RelayConsoleText.versionCheck, status: .ok, detail: facts.version),
                      check(facts.macOS)]
        checks.append(facts.canCreateKeys
            ? .init(name: RelayConsoleText.deviceKeyCheck, status: .ok, detail: RelayConsoleText.deviceKeyReady)
            : .init(name: RelayConsoleText.deviceKeyCheck, status: .fail, detail: RelayConsoleText.deviceKeyMissing,
                    fixHint: RelayConsoleText.deviceKeyFix))
        checks.append(facts.channel == .npx
            ? .init(name: RelayConsoleText.installCheck, status: .fail, detail: RelayConsoleText.installFromNpx,
                    fixHint: RelayConsoleText.installFix)
            : .init(name: RelayConsoleText.installCheck, status: .ok, detail: RelayConsoleText.installStable))
        checks.append(facts.enrolledHostname.map {
            .init(name: RelayConsoleText.relayCheck, status: .ok, detail: RelayConsoleText.relayPaired(host: $0))
        } ?? .init(name: RelayConsoleText.relayCheck, status: .info, detail: RelayConsoleText.relayNotPaired))
        return checks
    }

    /// The relay tunnel, as the agent last reported it. A report left by an agent that is gone
    /// says what the tunnel did, not what it does.
    static func tunnelRow(_ state: RelayTunnelState?, relayHost: String, writerIsAlive: Bool) -> Snapshot.Row {
        guard let state else { return .init(status: .wait, detail: RelayConsoleText.tunnelNoReport) }
        guard writerIsAlive else {
            return .init(status: .fail, detail: RelayConsoleText.tunnelHolderGone, note: relayHost)
        }
        switch state.phase {
        case .up: return .init(status: .ok, detail: RelayConsoleText.tunnelOnline, note: relayHost)
        case .connecting: return .init(status: .wait, detail: RelayConsoleText.tunnelConnecting, note: relayHost)
        case .waiting, .certificateBackOff, .stopped: return .init(status: .fail, detail: state.detail)
        }
    }

    /// The certificate of the relay hostname. One being obtained by ACME waits; one missing
    /// with nothing obtaining it fails.
    static func certificateRow(_ facts: RelayCertificateReport.Facts, now: Date) -> Snapshot.Row {
        let managed = facts.state != nil
        let lastError = facts.state.flatMap { state -> String? in
            guard let error = state.lastError, let at = state.lastErrorAt else { return nil }
            if let issued = state.lastIssuedAt, issued >= at { return nil }
            return error
        }
        switch facts.certificate {
        case .valid(let notAfter):
            let note = facts.state?.nextRenewal.map { RelayConsoleText.renewsIn(days: days(until: $0, now: now)) }
                ?? RelayConsoleText.expiresIn(days: days(until: notAfter, now: now))
            return .init(status: lastError == nil ? .ok : .info, detail: RelayConsoleText.certificateValid,
                         note: lastError ?? note)
        case .absent where managed:
            return .init(status: .wait, detail: RelayConsoleText.certificateObtaining, note: lastError)
        case .absent:
            return .init(status: .fail, detail: RelayConsoleText.certificateNone)
        case .unreadable:
            return .init(status: managed ? .wait : .fail, detail: RelayConsoleText.certificateUnreadable,
                         note: lastError)
        case .wrongName:
            return .init(status: managed ? .wait : .fail, detail: RelayConsoleText.certificateWrongName,
                         note: lastError)
        case .expired:
            return .init(status: managed ? .wait : .fail, detail: RelayConsoleText.certificateExpired,
                         note: lastError)
        }
    }

    /// The waiting requests, in the order serve listed them.
    static func pending(_ summaries: [ApprovalSummary]) -> [Snapshot.Pending] {
        summaries.map {
            Snapshot.Pending(client: $0.clientName, host: $0.redirectHost, ageS: UInt64(max(0, $0.ageSeconds)),
                             code: $0.code, address: $0.address)
        }
    }

    /// The grants, one row each, oldest first, joined with their clients for a name and the
    /// host the client's browser goes back to. A grant whose client is not stored belongs to a
    /// client built into the server, which is never listed.
    static func allowed(grants: [OAuthGrant], clients: [OAuthClient], timeZone: TimeZone = .current)
        -> [Snapshot.Allowed] {
        let byID = Dictionary(clients.map { ($0.clientID, $0) }, uniquingKeysWith: { first, _ in first })
        let day = formatter(sinceFormat, timeZone)
        let moment = formatter(momentFormat, timeZone)
        return grants.sorted { ($0.createdAt, $0.grantID) < ($1.createdAt, $1.grantID) }.compactMap { grant in
            guard let client = byID[grant.clientID], client.registration != .builtIn else { return nil }
            let host = client.redirectURIs.lazy.compactMap { URL(string: $0)?.host }.first ?? ""
            let name = TerminalText.clean(client.name, max: TimingConstants.oauthApprovalMaxFieldCharacters)
            return Snapshot.Allowed(id: grant.grantID, client: name, host: host,
                                    since: day.string(from: grant.createdAt),
                                    created: moment.string(from: grant.createdAt),
                                    renewed: moment.string(from: grant.lastUsedAt),
                                    ends: moment.string(from: grant.endsAt))
        }
    }

    private static func formatter(_ format: String, _ timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }

    private static func days(until date: Date, now: Date) -> Int {
        max(0, Int(date.timeIntervalSince(now) / secondsPerDay))
    }
}
