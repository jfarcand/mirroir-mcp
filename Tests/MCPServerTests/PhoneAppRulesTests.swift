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
// ABOUTME: The iPhone apps' rules in permissions.json: what is written, what of the owner's file stays, and what servers read.
// ABOUTME: Each test has a file of its own; the real one is never touched.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class PhoneAppRulesTests: XCTestCase {

    private var directory = ""
    private var path: String { directory + "/permissions.json" }

    override func setUp() { directory = NSTemporaryDirectory() + "phone-app-rules-" + UUID().uuidString }

    override func tearDown() { try? FileManager.default.removeItem(atPath: directory) }

    private func write(_ text: String) throws {
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func file() throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? NSDictionary)
    }

    private func policy() -> PermissionPolicy {
        let source = PermissionFile(paths: { [path] in [path] })
        return PermissionPolicy(skipPermissions: false, config: source.current().config, fileSource: { source.current() },
                                callerSource: { nil })
    }

    private func set(_ app: String, _ rule: PhoneAppRules.Rule) throws { try PhoneAppRules.set(app, to: rule, path: path) }

    func testAServerFollowsEachRuleWithoutARestart() throws {
        XCTAssertEqual(PhoneAppRules.current(path: path), PhoneAppRules())
        let policy = policy()
        try set("App Store", .ask)
        XCTAssertEqual(policy.appToAskAbout("app store"), "App Store")
        try set("App Store", .off)
        XCTAssertNil(policy.appToAskAbout("App Store"))
        XCTAssertNotEqual(policy.checkAppLaunch("App Store"), .allowed)
        XCTAssertEqual(PhoneAppRules.current(path: path).apps, [.init(name: "App Store", rule: .off)])
        try set("App Store", .on)
        XCTAssertEqual(policy.checkAppLaunch("App Store"), .allowed)
        XCTAssertEqual(try file(), [:])
    }

    func testTheOwnersOtherKeysStayAndAnAppListedTwiceIsOff() throws {
        try write(#"{"allow":["tap"],"askApps":["Mail","wallet"],"blockedApps":["Wallet"],"driving":{"on":true},"mine":[1]}"#)
        XCTAssertEqual(PhoneAppRules.current(path: path).apps, [.init(name: "Mail", rule: .ask), .init(name: "Wallet", rule: .off)])
        try set("Wallet", .ask)
        XCTAssertEqual(try file(), ["allow": ["tap"], "askApps": ["Mail", "Wallet"], "driving": ["on": true], "mine": [1]])
    }

    func testAFileThatCannotBeReadIsNotWritten() throws {
        for text in ["not json", #"{"askApps":"Mail"}"#] {
            try write(text)
            XCTAssertNotNil(PhoneAppRules.current(path: path).problem)
            XCTAssertThrowsError(try set("Mail", .off))
            XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), text)
        }
    }

    func testALinkedFileIsWrittenWhereItIsAndKeepsItsMode() throws {
        try write(#"{"allow":["*"]}"#)
        let real = directory + "/real.json"
        try FileManager.default.moveItem(atPath: path, toPath: real)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: real)
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: real)
        try set("Mail", .off)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: path), real)
        XCTAssertEqual(try file(), ["allow": ["*"], "blockedApps": ["Mail"]])
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: real)[.posixPermissions] as? Int, 0o600)
    }

    func testTheChoiceForThisMacsAppsAndTheAppsRulesKeepEachOther() throws {
        try set("Mail", .ask)
        XCTAssertEqual(LocalAccess.current(path: path), .undecided)
        try LocalAccess.everything.save(path: path)
        try set("Wallet", .off)
        XCTAssertEqual(LocalAccess.current(path: path), .everything)
        try LocalAccess.lookOnly.save(path: path)
        XCTAssertEqual(try file(), ["allow": [String](), "askApps": ["Mail"], "blockedApps": ["Wallet"]])
    }

    @MainActor
    func testAnAppSetBackToOnStaysInTheListInItsPlace() {
        let rules = PhoneAppRules(apps: [.init(name: "Wallet", rule: .off)])
        XCTAssertEqual(MenuBarPhoneAppsView.rows(rules, kept: ["Mail", "wallet"]),
                       [.init(name: "Mail", rule: .on), .init(name: "Wallet", rule: .off)])
    }
}
