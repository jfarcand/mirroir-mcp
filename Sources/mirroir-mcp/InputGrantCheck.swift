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
// ABOUTME: The passive check that this process may post input events, shared by doctor and check_health.
// ABOUTME: Asks macOS without posting anything, so it fits a read-only tool.

import ApplicationServices
import CoreGraphics
import Foundation
import HelperLib

/// Whether macOS lets this process post the keyboard and pointer events every
/// input tool sends. macOS answers it separately from the Accessibility trust
/// check, through its own preflight, so the two are reported as two lines;
/// both are granted in the pane `PermissionGuidance.Pane.accessibility` names.
enum InputGrantCheck {

    /// The check's name in `doctor` and `check_health`.
    static let name = "Event posting"

    /// Report the grant without requesting it: the preflight never shows a
    /// prompt and never posts an event.
    ///
    /// - Parameters:
    ///   - grantee: what holds this process's grants, named in the fix hint.
    ///   - preflight: asks macOS for the grant; the system call outside tests.
    static func run(grantee: HostApp.Grantee?,
                    preflight: () -> Bool = { CGPreflightPostEventAccess() }) -> DoctorCheck {
        if preflight() {
            return DoctorCheck(name: name, status: .passed, detail: "permitted", fixHint: nil)
        }
        return DoctorCheck(
            name: name,
            status: .failed,
            detail: "not permitted: macOS may drop the taps, swipes and keys mirroir posts",
            fixHint: PermissionGuidance.hint(.accessibility, grantee: grantee),
            fixURL: PermissionGuidance.Pane.accessibility.url)
    }

    /// The two grants every input needs, Accessibility then event posting, as
    /// this Mac holds them now.
    @Sendable static func live() -> [DoctorCheck] {
        let grantee = HostApp.current
        return [DoctorCommand.checkAccessibility(grantee: grantee), run(grantee: grantee)]
    }

    /// The warning an input tool's reply carries when a grant input needs is
    /// missing: macOS drops the events without an error, so the call can look
    /// successful while nothing reached the phone. Nil when every grant passed.
    static func warning(_ grants: [DoctorCheck]) -> String? {
        let missing = grants.filter { $0.status == .failed }
        guard !missing.isEmpty else { return nil }
        let lines = missing.map { "\($0.name): \($0.detail)" + ($0.fixHint.map { " — \($0)" } ?? "") }
        return "Warning: input may not have reached the phone. "
            + lines.joined(separator: " ") + " " + AgentInstruction.waitForUser
    }

    /// The checks in `grants` that matter to a call: event posting only when it
    /// posted to the HID event tap (`HIDEventTap`). An event sent to the
    /// iPhone Mirroring window arrives without that grant.
    static func needed(_ grants: [DoctorCheck], postedToHID: Bool) -> [DoctorCheck] {
        postedToHID ? grants : grants.filter { $0.name != name }
    }

    /// Only the grants input lacks, for the check that runs after every input
    /// tool. While both grants hold it costs two system calls: naming the app
    /// that holds them walks the process tree and reads its bundle, so that is
    /// done only to word the fix for a missing grant.
    ///
    /// - Parameters:
    ///   - trusted: the Accessibility trust check; the system call outside tests.
    ///   - preflight: the event-posting check; the system call outside tests.
    ///   - grantee: names the app that holds this process's grants.
    static func missing(trusted: () -> Bool = { AXIsProcessTrusted() },
                        preflight: () -> Bool = { CGPreflightPostEventAccess() },
                        grantee: () -> HostApp.Grantee? = { HostApp.current }) -> [DoctorCheck] {
        let accessibility = trusted()
        let posting = preflight()
        if accessibility && posting { return [] }
        let holder = grantee()
        var lacking: [DoctorCheck] = []
        if !accessibility {
            lacking.append(DoctorCommand.checkAccessibility(grantee: holder, trusted: false))
        }
        if !posting {
            lacking.append(run(grantee: holder, preflight: { false }))
        }
        return lacking
    }

    /// The check as one `check_health` line: `[ok]`, `[WARN]` or `[FAIL]`,
    /// then the name, the detail and the fix.
    static func healthLine(_ check: DoctorCheck) -> String {
        let mark: String
        switch check.status {
        case .passed: mark = "[ok]"
        case .warned: mark = "[WARN]"
        case .failed: mark = "[FAIL]"
        }
        let fix = check.fixHint.map { " — \($0)" } ?? ""
        return "\(mark) \(check.name): \(check.detail)\(fix)"
    }
}
