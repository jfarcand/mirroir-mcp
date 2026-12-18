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
// ABOUTME: What the certificate watch tells the owner: the lines of `relay status`, doctor's check, the notification and
// ABOUTME: the log line of an alarm, each with what to do. Read-only: it formats the watch's record.

import Foundation

/// The certificate watch, in words.
enum CertificateWatchReport {

    static let doctorName = "Relay certificate watch"
    /// Hex characters of a certificate's SHA-256 shown, and enough to name it to `relay trust-certificate`.
    static let shownDigestLength = 16

    /// What to do about an alarm, for every place that shows one.
    static func advice(_ alarms: [CertificateAlarm]) -> String {
        let trust = alarms.map { "`mirroir-mcp relay trust-certificate \(shortDigest($0))`" }
            .joined(separator: ", ")
        return "If you ordered it, accept it with \(trust); serve uses the relay again at its next start. "
            + "If you do not recognise it, someone who controls the relay's DNS or holds this Mac's relay key may "
            + "be able to impersonate this Mac: keep relay serving off, use public mode without the relay, and "
            + "pair again with `mirroir-mcp relay enroll --relay <url> --new-key`."
    }

    /// The first hex characters of the alarm's certificate digest.
    static func shortDigest(_ alarm: CertificateAlarm) -> String {
        String(alarm.certSHA256.prefix(shownDigestLength))
    }

    /// One alarm, described.
    static func describe(_ alarm: CertificateAlarm) -> String {
        "a certificate for \(alarm.dnsNames.joined(separator: ", ")), valid from \(stamp(alarm.notBefore)) "
            + "(SHA-256 \(shortDigest(alarm))…, key SHA-256 \(alarm.pubkeySHA256.prefix(shownDigestLength))…)"
    }

    /// The debug log's line for a new alarm.
    static func logLine(_ alarm: CertificateAlarm, hostname: String) -> String {
        "ALARM: \(describe(alarm)) was logged for \(hostname), and this Mac did not order it "
            + "(Cert Spotter id \(alarm.id), certificate SHA-256 \(alarm.certSHA256)); "
            + "serving through the relay stops until you act"
    }

    /// The macOS notification for new alarms.
    static func notification(_ alarms: [CertificateAlarm], hostname: String) -> (title: String, message: String) {
        (title: "A certificate this Mac did not order was issued for its relay address",
         message: "\(hostname): \(alarms.count) such certificate(s) in the public logs, and serving through the "
            + "relay stopped. Run `mirroir-mcp relay status` to see what to do.")
    }

    /// The tunnel state's line while an alarm holds the tunnel off.
    static func tunnelLine(hostname: String) -> String {
        "tunnel stopped and will not reconnect: a certificate for \(hostname) that this Mac did not order "
            + "appeared in the public logs; `mirroir-mcp relay status` shows it and what to do"
    }

    /// The lines `relay status` prints.
    static func lines(_ state: CertificateWatchState?, hostname: String, now: Date) -> [String] {
        let alarms = state?.openAlarms ?? []
        guard alarms.isEmpty else {
            return alarms.map { "Certificate watch: ALARM, \(describe($0)) was logged and this Mac did not order it." }
                + ["Serving through the relay is off until you act. " + advice(alarms)]
        }
        return ["Certificate watch: " + summary(state, now: now)]
    }

    /// Doctor's check, for a Mac that is enrolled.
    static func check(_ state: CertificateWatchState?, hostname: String, now: Date) -> DoctorCheck {
        let alarms = state?.openAlarms ?? []
        guard alarms.isEmpty else {
            return DoctorCheck(name: doctorName, status: .failed,
                               detail: alarms.map { "\(describe($0)) was logged, not ordered by this Mac" }
                                   .joined(separator: "; ") + "; serving through the relay is off",
                               fixHint: advice(alarms))
        }
        let detail = summary(state, now: now)
        if failedLast(state) {
            return DoctorCheck(name: doctorName, status: .warned, detail: detail,
                               fixHint: "serve keeps serving and checks again about an hour later; the line says "
                                   + "why the last check failed.")
        }
        if stale(state, now: now) {
            return DoctorCheck(name: doctorName, status: .warned, detail: detail,
                               fixHint: "the watch runs only while `serve --relay` runs: start it, or restart it "
                                   + "if it is running.")
        }
        return DoctorCheck(name: doctorName, status: .passed, detail: detail, fixHint: nil)
    }

    /// When the logs were last read, or why not.
    private static func summary(_ state: CertificateWatchState?, now: Date) -> String {
        guard let state, state.lastCheckedAt != nil || state.lastErrorAt != nil else {
            return "not checked yet; `serve --relay` reads the public logs for this hostname about once an hour"
        }
        if failedLast(state), let error = state.lastError {
            let since = state.lastCheckedAt.map { "since \(stamp($0))" } ?? "yet"
            return "not checked \(since): \(error)"
        }
        let trusted = state.alarms.count - state.openAlarms.count
        let accepted = trusted > 0 ? " (\(trusted) accepted by you)" : ""
        let checked = stamp(state.lastCheckedAt ?? Date.distantPast)
        if stale(state, now: now) {
            return "not checked since \(checked): no check has finished since, and the watch runs only while "
                + "`serve --relay` runs" + accepted
        }
        return "last checked \(checked); no certificate this Mac did not order" + accepted
    }

    /// Whether the last check failed.
    private static func failedLast(_ state: CertificateWatchState?) -> Bool {
        guard let state, let failed = state.lastErrorAt else { return false }
        guard let checked = state.lastCheckedAt else { return true }
        return failed > checked
    }

    /// Whether the last successful check is older than the watch would leave it.
    private static func stale(_ state: CertificateWatchState?, now: Date) -> Bool {
        guard let checked = state?.lastCheckedAt else { return false }
        return now.timeIntervalSince(checked) > CertificateWatchPolicy.staleAfter
    }

    private static func stamp(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }
}
