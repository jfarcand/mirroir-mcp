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
// ABOUTME: `mirroir-mcp relay trust-certificate <sha256-prefix>`: the owner accepts a certificate the watch raised an alarm for
// ABOUTME: as theirs. Its key is then known, the alarm no longer holds the tunnel off, and serve uses the relay at its next start.

import Foundation

/// Answers one alarm of the certificate watch.
enum RelayTrustCertificate {

    /// The verb after `relay`.
    static let verb = "trust-certificate"
    /// Hex characters a prefix needs, so it names one certificate and not any.
    static let minimumPrefixLength = 8

    /// Why the certificate could not be accepted. Each description names the fix.
    enum Failure: LocalizedError, Equatable {
        case notEnrolled
        case notHex(String)
        case tooShort(Int)
        case noAlarm
        case noMatch(String, open: [String])
        case ambiguous(String, matches: [String])

        var errorDescription: String? {
            switch self {
            case .notEnrolled:
                return "This Mac is not enrolled with a relay, so the certificate watch has nothing to accept."
            case .notHex(let prefix):
                return "\(prefix) is not hexadecimal: give the start of the certificate's SHA-256 that "
                    + "`mirroir-mcp relay status` shows."
            case .tooShort(let count):
                return "Give at least \(minimumPrefixLength) characters of the certificate's SHA-256, not \(count)."
            case .noAlarm:
                return "The certificate watch has no alarm to answer."
            case .noMatch(let prefix, let open):
                return "No alarm is for a certificate whose SHA-256 starts with \(prefix). Open alarms: "
                    + open.joined(separator: ", ") + "."
            case .ambiguous(let prefix, let matches):
                return "\(prefix) names more than one certificate (\(matches.joined(separator: ", "))): give more "
                    + "characters."
            }
        }
    }

    /// Accept the certificate whose SHA-256 starts with `prefix` for the hostname this Mac is enrolled as.
    ///
    /// - Returns: What to print.
    /// - Throws: `Failure`, the enrolment's error, or the watch record's write error.
    static func trust(prefix raw: String, directory: String, now: Date) throws -> String {
        guard let enrolment = try RelayEnrolmentStore.load(from: directory) else { throw Failure.notEnrolled }
        let prefix = raw.trimmingCharacters(in: .whitespaces).lowercased()
        guard prefix.allSatisfy(\.isHexDigit) else { throw Failure.notHex(raw) }
        guard prefix.count >= minimumPrefixLength else { throw Failure.tooShort(prefix.count) }
        // Read, changed and saved under the record's lock: an alarm serve's watch saves meanwhile is kept.
        let (alarm, remaining) = try CertificateWatchState.update(hostname: enrolment.deviceHostname,
                                                                  in: directory) { state in
            let open = state.openAlarms
            guard !open.isEmpty else { throw Failure.noAlarm }
            let matches = open.filter { $0.certSHA256.hasPrefix(prefix) }
            guard let alarm = matches.first else {
                throw Failure.noMatch(prefix, open: open.map(CertificateWatchReport.shortDigest))
            }
            guard matches.count == 1 else {
                throw Failure.ambiguous(prefix, matches: matches.map(CertificateWatchReport.shortDigest))
            }
            for index in state.alarms.indices where state.alarms[index].id == alarm.id {
                state.alarms[index].trustedAt = now
            }
            if !state.trustedKeys.contains(alarm.pubkeySHA256) { state.trustedKeys.append(alarm.pubkeySHA256) }
            return (alarm, state.openAlarms.count)
        }
        let next = remaining == 0
            ? "Restart serve to use the relay again."
            : "\(remaining) other alarm(s) still keep the relay off: `mirroir-mcp relay status` lists them."
        return "Accepted the certificate \(alarm.certSHA256) for \(alarm.dnsNames.joined(separator: ", ")) as "
            + "this Mac's.\n" + next
    }
}
