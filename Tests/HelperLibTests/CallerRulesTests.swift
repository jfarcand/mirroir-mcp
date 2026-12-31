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
// ABOUTME: What each level and switch lets a connected app do, through the real PermissionPolicy.
// ABOUTME: The rules narrow permissions.json and never widen it, whatever flags the server runs with.

import XCTest
@testable import HelperLib

final class CallerRulesTests: XCTestCase {

    private func policy(_ rules: CallerRules?, skip: Bool = true, config: PermissionConfig? = nil) -> PermissionPolicy {
        PermissionPolicy(skipPermissions: skip, config: config, drivingSource: { nil }, callerSource: { rules })
    }

    private func allowedTools(_ rules: CallerRules?) -> Set<String> {
        let policy = policy(rules)
        return Set(ToolTraits.byTool.keys.filter { policy.checkTool($0) == .allowed })
    }

    func testEveryToolIsClassifiedAndAnUnknownOneNeedsEverything() {
        XCTAssertEqual(Set(CallerNeed.byTool.keys), Set(ToolTraits.byTool.keys))
        XCTAssertEqual(CallerNeed.of("made_up_tool"), .everything)
        XCTAssertEqual(CallerNeed.of("TAP"), .tapAndType)
    }

    func testLookOnlyRunsReadersAlone() {
        XCTAssertEqual(allowedTools(.lookOnly), [
            "screenshot", "describe_screen", "classify_screen", "get_orientation", "status", "check_health",
            "list_targets", "list_skills", "get_skill",
        ])
        XCTAssertTrue(allowedTools(.lookOnly).isSubset(of: PermissionPolicy.readonlyTools))
    }

    func testEverythingAndTheOwnerRunEveryTool() {
        XCTAssertEqual(allowedTools(.everything), Set(ToolTraits.byTool.keys))
        XCTAssertEqual(allowedTools(nil), Set(ToolTraits.byTool.keys))
    }

    func testChoosingStartsWithInputAndNothingElse() {
        let tools = allowedTools(.chosen)
        XCTAssertTrue(tools.isSuperset(of: ["tap", "type_text", "launch_app", "run_steps", "describe_screen"]))
        XCTAssertTrue(tools.isDisjoint(with: [
            "read_clipboard", "notifications", "open_notification", "set_network", "listen", "start_recording",
            "generate_skill", "save_note", "switch_target", "spotlight", "press_app_switcher",
        ]))
    }

    func testEachSwitchOpensItsOwnTools() {
        var rules = CallerRules.chosen
        rules.tapAndType = false
        XCTAssertEqual(allowedTools(rules), allowedTools(.lookOnly))
        rules.readCopiedText = true
        XCTAssertEqual(allowedTools(rules).subtracting(allowedTools(.lookOnly)), ["read_clipboard"])
        rules.readNotifications = true
        XCTAssertFalse(allowedTools(rules).contains("open_notification"), "pressing a banner is a tap too")
        rules.tapAndType = true
        XCTAssertTrue(allowedTools(rules).contains("open_notification"))
        rules.changeSettings = true
        XCTAssertTrue(allowedTools(rules).contains("set_network"))
        XCTAssertFalse(allowedTools(rules).contains("spotlight"), "the App Store is still closed")
        rules.installApps = true
        XCTAssertTrue(allowedTools(rules).contains("spotlight"), "no app is kept closed any more")
    }

    func testTheRulesHoldUnderSkipPermissionsAndAPerAppAllow() {
        let config = PermissionConfig(allow: ["*"], blockedApps: [], perApp: ["Notes": .init(allow: ["tap"])])
        for skip in [true, false] {
            let policy = policy(.lookOnly, skip: skip, config: config)
            XCTAssertNotEqual(policy.checkTool("tap"), .allowed)
            XCTAssertNotEqual(policy.checkTool("tap", forApp: "Notes"), .allowed)
        }
    }

    func testTheRulesNeverWidenWhatThisMacAllows() {
        let policy = policy(.everything, skip: false, config: PermissionConfig(allow: [], blockedApps: ["Wallet"]))
        XCTAssertNotEqual(policy.checkTool("tap"), .allowed)
        XCTAssertNotEqual(policy.checkAppLaunch("Wallet"), .allowed)
    }

    func testARefusedToolStaysListedSoAWideningAppliesAtOnce() {
        XCTAssertTrue(policy(.lookOnly).isToolVisible("tap"))
    }

    // MARK: - Apps

    func testTheAppStoreFollowsItsSwitchWhateverTheList() {
        var rules = CallerRules.chosen
        XCTAssertNotEqual(policy(rules).checkAppLaunch("app store"), .allowed)
        XCTAssertEqual(policy(rules).checkAppLaunch("Maps"), .allowed)
        rules.installApps = true
        rules.otherApps = false
        rules.apps = [.init("Maps", opens: true)]
        XCTAssertEqual(policy(rules).checkAppLaunch("App Store"), .allowed)
        rules.installApps = false
        rules.apps = [.init("App Store", opens: true)]
        XCTAssertNotEqual(policy(rules).checkAppLaunch("App Store"), .allowed)
    }

    func testTheListsNameWhatOpens() {
        var rules = CallerRules(level: .chosen, otherApps: false, apps: [.init("Notes", opens: true), .init("Santé", opens: true)])
        XCTAssertEqual(policy(rules).checkAppLaunch("notes"), .allowed)
        XCTAssertNotEqual(policy(rules).checkAppLaunch("Mail"), .allowed)
        rules.apps = []
        XCTAssertNotEqual(policy(rules).checkAppLaunch("Notes"), .allowed, "an empty list opens nothing")
        rules.otherApps = true
        rules.apps = [.init("Mail", opens: false)]
        XCTAssertNotEqual(policy(rules).checkAppLaunch("Mail"), .allowed)
        XCTAssertEqual(policy(rules).checkAppLaunch("Notes"), .allowed)
    }

    func testAListKeptFromAnEarlierChoiceDoesNotApplyToEverything() {
        let rules = CallerRules(level: .everything, otherApps: false, apps: [.init("Notes", opens: true)])
        XCTAssertEqual(policy(rules).checkAppLaunch("Mail"), .allowed)
        XCTAssertFalse(rules.limitsApps)
    }

    func testStoreLinksAreRefusedUntilInstallingIsAllowed() {
        for url in ["https://apps.apple.com/app/id1", "itunes.apple.com/x", "https://testflight.apple.com/join/a",
                    "HTTPS://APPS.APPLE.COM/ca", "itms-apps://itunes.apple.com/app/id1"] {
            XCTAssertNotEqual(policy(.chosen).checkURLOpen(url), .allowed, url)
        }
        XCTAssertEqual(policy(.chosen).checkURLOpen("https://www.apple.com"), .allowed)
        XCTAssertEqual(policy(.chosen).checkURLOpen("https://notapps.apple.com.example.org"), .allowed)
        var rules = CallerRules.chosen
        rules.installApps = true
        XCTAssertEqual(policy(rules).checkURLOpen("https://apps.apple.com/app/id1"), .allowed)
    }

    func testALinkWhoseSiteCannotBeReadAsABrowserReadsItIsRefused() {
        for url in ["https:apps.apple.com/app/id1", "https:///apps.apple.com/app/id1", "https:/apps.apple.com/x",
                    "https:\\\\apps.apple.com\\x", "ht\ntps://apps.apple.com/x", "https://apps.apple.com./x",
                    "https://user@apps.apple.com/x", "apps.apple.com:443/x", "itms-apps:itunes.apple.com/x", "", "https://"] {
            XCTAssertNotEqual(policy(.chosen).checkURLOpen(url), .allowed, url)
        }
        for url in ["example.com/x", "https://example.com:8080/x", "https://example.com/?next=https://apps.apple.com", "http://192.168.1.4/"] {
            XCTAssertEqual(policy(.chosen).checkURLOpen(url), .allowed, url)
        }
    }

    func testTheSettingsAppFollowsItsOwnSwitchInEachLanguage() {
        let settings = ["Settings", "Réglages"]
        func open(_ rules: CallerRules, _ name: String) -> Bool {
            PermissionPolicy(skipPermissions: true, config: nil, drivingSource: { nil }, callerSource: { rules },
                             settingsNames: settings).checkAppLaunch(name) == .allowed
        }
        var rules = CallerRules(level: .chosen, installApps: true)
        XCTAssertFalse(open(rules, "Réglages"))
        XCTAssertFalse(open(rules, "settings"))
        XCTAssertTrue(open(rules, "Maps"))
        rules.changeSettings = true
        XCTAssertTrue(open(rules, "Réglages"))
        XCTAssertFalse(rules.limitsApps)
    }

    func testAnAppWhoseAccessWasWithdrawnMayDoNothing() {
        XCTAssertEqual(allowedTools(.removed), [])
    }

    // MARK: - The call's scope

    func testThePolicyReadsTheRulesOfTheRunningCallAtEachCheck() {
        let policy = PermissionPolicy(skipPermissions: true, config: nil, drivingSource: { nil })
        XCTAssertEqual(policy.checkTool("tap"), .allowed)
        CallerScope.$rules.withValue({ .lookOnly }) { XCTAssertNotEqual(policy.checkTool("tap"), .allowed) }
        XCTAssertEqual(policy.checkTool("tap"), .allowed)
    }

    func testACallerThatCameWithNoRulesMayOnlyLook() {
        XCTAssertEqual(MCPCallControl(caller: "g1").callerRules?(), .lookOnly)
        XCTAssertNil(MCPCallControl().callerRules)
    }

    func testRulesSurviveTheirFile() throws {
        let rules = CallerRules(level: .chosen, tapAndType: false, installApps: true, apps: [.init("Mail", opens: false)])
        XCTAssertEqual(try JSONDecoder().decode(CallerRules.self, from: JSONEncoder().encode(rules)), rules)
    }
}
