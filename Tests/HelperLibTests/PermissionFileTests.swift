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
// ABOUTME: Tests PermissionFile and the policy over it: an edit applies to the next call, a typo never empties the lists.
// ABOUTME: Real files in a temporary directory, checked through the same calls the tools make.

import Foundation
import XCTest
@testable import HelperLib

final class PermissionFileTests: XCTestCase {

    private var directory = URL(fileURLWithPath: NSTemporaryDirectory())

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func path(_ name: String) -> String { directory.appendingPathComponent(name).path }

    private func write(_ json: String, _ name: String = "global.json") throws {
        try Data(json.utf8).write(to: URL(fileURLWithPath: path(name)))
    }

    /// A policy started now with every permission skipped, as the server builds it.
    private func policy() -> PermissionPolicy {
        let paths = [path("local.json"), path("global.json")]
        let file = PermissionFile(paths: { paths })
        return PermissionPolicy(skipPermissions: true, config: file.current().config, fileSource: { file.current() })
    }

    private func refusal(_ policy: PermissionPolicy, _ app: String) -> String? {
        if case .denied(let reason) = policy.checkAppLaunch(app) { return reason }
        return nil
    }

    func testAnEditAppliesWithoutARestart() throws {
        let policy = policy()
        XCTAssertNil(refusal(policy, "Wallet"))
        XCTAssertFalse(policy.restrictsApps)

        try write(#"{"blockedApps": ["Wallet"], "skipElements": ["Delete"]}"#)
        XCTAssertNotNil(refusal(policy, "Wallet"))
        XCTAssertTrue(policy.restrictsApps)
        XCTAssertEqual(policy.skipElements, ["Delete"])

        try write(#"{"blockedApps": []}"#)
        XCTAssertNil(refusal(policy, "Wallet"))
        XCTAssertFalse(policy.restrictsApps)
        XCTAssertEqual(policy.skipElements, [])
    }

    func testATypoKeepsTheListsReadBefore() throws {
        try write(#"{"blockedApps": ["Wallet"], "skipElements": ["Delete"], "driving": {"on": true, "allowedApps": ["Mail"]}}"#)
        let policy = policy()
        XCTAssertNil(policy.fileWarning)

        try write(#"{"blockedApps": ["Wallet" "Mail"]}"#)
        XCTAssertTrue(refusal(policy, "Wallet")?.contains("blocked by permissions config") == true)
        XCTAssertNil(refusal(policy, "Mail"))
        XCTAssertEqual(policy.skipElements, ["Delete"])
        XCTAssertNotNil(policy.driving)
        XCTAssertTrue(policy.fileWarning?.contains(path("global.json")) == true)
        XCTAssertTrue(policy.fileWarning?.contains("held before still apply") == true)
    }

    /// The server started on a broken file: its lists are unknown, so no app opens, permissions skipped or not.
    func testATypoFromTheStartOpensNoApp() throws {
        try write(#"{"blockedApps": "Wallet"}"#)
        let policy = policy()
        XCTAssertTrue(policy.restrictsApps)
        XCTAssertTrue(refusal(policy, "Mail")?.contains("blockedApps") == true, "it names the place in the file")
        XCTAssertTrue(policy.fileWarning?.contains("No app is opened") == true)

        try write(#"{"blockedApps": ["Wallet"]}"#)
        XCTAssertNil(refusal(policy, "Mail"))
        XCTAssertNotNil(refusal(policy, "Wallet"))
        XCTAssertNil(policy.fileWarning)
    }

    func testARemovedFileLeavesNoRules() throws {
        try write(#"{"blockedApps": ["Wallet"]}"#)
        let policy = policy()
        try FileManager.default.removeItem(atPath: path("global.json"))
        XCTAssertNil(refusal(policy, "Wallet"))
        XCTAssertNil(policy.fileWarning)
    }

    func testTheProjectFileComesFirst() throws {
        try write(#"{"blockedApps": ["Wallet"]}"#)
        try write(#"{"blockedApps": ["Mail"]}"#, "local.json")
        let policy = policy()
        XCTAssertNil(refusal(policy, "Wallet"))
        XCTAssertNotNil(refusal(policy, "Mail"))
    }

    /// A refusal sends the owner to the file that holds the rule, not to the global one by habit.
    func testTheFileNamedIsTheOneInForce() throws {
        let paths = [path("local.json"), path("global.json")]
        XCTAssertEqual(PermissionFile.pathInForce(paths), path("global.json"), "none exists: the one to create")
        try write("{}", "local.json")
        XCTAssertEqual(PermissionFile.pathInForce(paths), path("local.json"))
        XCTAssertEqual(
            PermissionFile.pathInForce([PermissionPolicy.globalConfigDir + "/permissions.json"]),
            "~/.mirroir-mcp/permissions.json")
    }
}
