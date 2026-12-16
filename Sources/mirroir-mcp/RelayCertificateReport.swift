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
// ABOUTME: What `relay status` and doctor say about the relay hostname's certificate: present or not, its expiry,
// ABOUTME: the next renewal and the last ACME error. Read-only: it reads the certificate file and the ACME state file.

import Foundation
import HelperLib
import Security

/// The certificate of the relay hostname, as status and doctor report it.
enum RelayCertificateReport {

    /// What is known about the certificate.
    struct Facts: Equatable {
        enum Certificate: Equatable {
            case absent
            case unreadable
            case wrongName
            case expired(Date)
            case valid(notAfter: Date)
        }

        let certificate: Certificate
        /// The ACME manager's record, when serve manages the certificate.
        let state: ACMEState?
    }

    static let doctorName = "Relay certificate"

    /// Read the certificate at `certificatePath` and the ACME state in `stateDirectory`.
    static func facts(certificatePath: String, hostname: String, stateDirectory: String, now: Date) -> Facts {
        let state = ACMEState.load(from: stateDirectory).flatMap { $0.hostname == hostname ? $0 : nil }
        guard FileManager.default.fileExists(atPath: certificatePath) else {
            return Facts(certificate: .absent, state: state)
        }
        guard let pem = try? String(contentsOfFile: certificatePath, encoding: .utf8),
              let leaf = (try? TLSIdentityLoader.parseCertificates(pem))?.first,
              let notAfter = TLSListener.notAfter(leaf) else {
            return Facts(certificate: .unreadable, state: state)
        }
        guard TLSListener.covers(leaf, host: hostname) else { return Facts(certificate: .wrongName, state: state) }
        guard notAfter > now else { return Facts(certificate: .expired(notAfter), state: state) }
        return Facts(certificate: .valid(notAfter: notAfter), state: state)
    }

    /// The lines `relay status` prints.
    static func lines(_ facts: Facts, certificatePath: String, hostname: String, now: Date) -> [String] {
        var lines: [String]
        switch facts.certificate {
        case .absent: lines = ["Certificate: none at \(certificatePath)"]
        case .unreadable: lines = ["Certificate: \(certificatePath) cannot be read as a PEM certificate"]
        case .wrongName: lines = ["Certificate: \(certificatePath) does not name \(hostname)"]
        case .expired(let date): lines = ["Certificate: \(certificatePath) expired on \(stamp(date))"]
        case .valid(let notAfter):
            lines = ["Certificate: \(certificatePath), expires \(stamp(notAfter)) (\(days(until: notAfter, now: now)) days)"]
        }
        guard let state = facts.state else {
            lines.append("ACME: off; `serve --relay --acme-agree-tos` obtains and renews it")
            return lines
        }
        lines.append("ACME: \(state.directory)")
        if let renewal = state.nextRenewal { lines.append("Next renewal: \(stamp(renewal))") }
        if let error = lastError(state) { lines.append("Last ACME error: \(error)") }
        if let attempt = state.nextAttempt, attempt > now { lines.append("Next ACME attempt: \(stamp(attempt))") }
        return lines
    }

    /// Doctor's check, for a Mac that is enrolled.
    static func check(_ facts: Facts, certificatePath: String, hostname: String, now: Date) -> DoctorCheck {
        let detail = lines(facts, certificatePath: certificatePath, hostname: hostname, now: now)
            .joined(separator: "; ")
        let managed = facts.state != nil
        let acmeFix = "Run serve with --relay --acme-agree-tos, which obtains it through the relay, "
            + "or put a certificate for \(hostname) in \(certificatePath)."
        switch facts.certificate {
        case .valid where managed && lastError(facts.state) != nil:
            return DoctorCheck(name: doctorName, status: .warned, detail: detail,
                               fixHint: "The last renewal attempt failed; serve tries again at the time shown.")
        case .valid(let notAfter) where days(until: notAfter, now: now) < TimingConstants.tlsExpiryWarningDays:
            return DoctorCheck(name: doctorName, status: .warned, detail: detail,
                               fixHint: managed ? "Renewal is overdue: check the last ACME error." : acmeFix)
        case .valid:
            return DoctorCheck(name: doctorName, status: .passed, detail: detail, fixHint: nil)
        case .absent, .unreadable, .wrongName, .expired:
            return DoctorCheck(name: doctorName, status: managed ? .warned : .failed, detail: detail,
                               fixHint: managed ? "serve --relay obtains it once the tunnel is up; the line says "
                                   + "what happened last." : acmeFix)
        }
    }

    /// The last error, when nothing was issued after it.
    private static func lastError(_ state: ACMEState?) -> String? {
        guard let state, let error = state.lastError, let at = state.lastErrorAt else { return nil }
        if let issued = state.lastIssuedAt, issued >= at { return nil }
        return "\(error) (\(stamp(at)))"
    }

    private static func days(until date: Date, now: Date) -> Int {
        max(0, Int(date.timeIntervalSince(now) / 86_400))
    }

    private static func stamp(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }
}
