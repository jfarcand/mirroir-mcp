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
// ABOUTME: Tests for the PermissionPolicy permission engine.
// ABOUTME: Covers tool classification, fail-closed defaults, skip mode, allow/deny lists, and case sensitivity.

import Foundation
import Testing
@testable import HelperLib

// MARK: - Tool Classification

@Suite("PermissionPolicy - Classification")
struct PermissionClassificationTests {

    @Test("readonly and mutating sets are disjoint")
    func setsAreDisjoint() {
        let overlap = PermissionPolicy.readonlyTools.intersection(PermissionPolicy.mutatingTools)
        #expect(overlap.isEmpty, "Readonly and mutating sets must not overlap: \(overlap)")
    }

    @Test("all tools are classified")
    func allToolsClassified() {
        let total = PermissionPolicy.readonlyTools.count + PermissionPolicy.mutatingTools.count
        #expect(total == 47, "Expected 47 tools, got \(total)")
    }

    @Test("readonly tools contains expected tools")
    func readonlyContents() {
        let expected: Set<String> = [
            "screenshot", "describe_screen", "start_recording",
            "stop_recording", "get_orientation", "status",
            "check_health", "list_targets", "list_skills",
            "get_skill", "calibrate_component", "classify_screen", "get_notes",
            "listen", "notifications",
        ]
        #expect(PermissionPolicy.readonlyTools == expected)
    }

    @Test("mutating tools contains expected tools")
    func mutatingContents() {
        let expected: Set<String> = [
            "tap", "swipe", "drag", "type_text", "press_key",
            "long_press", "double_tap", "touch", "pinch", "rotate", "hold_keys", "shake", "launch_app",
            "open_url", "press_home", "press_app_switcher", "press_back",
            "spotlight", "scroll_to", "scroll_to_top", "read_clipboard", "reset_app", "restart_mirroring", "measure", "set_network",
            "switch_target", "record_step", "save_compiled",
            "generate_skill", "run_steps", "save_note", "open_notification",
        ]
        #expect(PermissionPolicy.mutatingTools == expected)
    }

    @Test("annotation sets only name mutating tools")
    func annotationSetsAreMutating() {
        #expect(PermissionPolicy.nonDestructiveTools.isSubset(of: PermissionPolicy.mutatingTools))
        #expect(PermissionPolicy.idempotentTools.isSubset(of: PermissionPolicy.mutatingTools))
    }

    @Test("observation is annotated read-only")
    func readonlyAnnotations() {
        #expect(PermissionPolicy.annotations(for: "describe_screen") == [
            "readOnlyHint": .bool(true), "destructiveHint": .bool(false), "idempotentHint": .bool(true),
            "openWorldHint": .bool(true),
        ])
    }

    @Test("only tools that touch local files are closed-world")
    func openWorldAnnotations() {
        #expect(PermissionPolicy.annotations(for: "get_skill")["openWorldHint"] == .bool(false))
        #expect(PermissionPolicy.annotations(for: "save_note")["openWorldHint"] == .bool(false))
        #expect(PermissionPolicy.annotations(for: "tap")["openWorldHint"] == .bool(true))
        #expect(PermissionPolicy.annotations(for: "an_unknown_tool")["openWorldHint"] == .bool(true))
        #expect(PermissionPolicy.closedWorldTools.isSubset(
            of: PermissionPolicy.readonlyTools.union(PermissionPolicy.mutatingTools)))
    }

    @Test("a tap may destroy, going home may not")
    func destructiveAnnotations() {
        #expect(PermissionPolicy.annotations(for: "tap")["destructiveHint"] == .bool(true))
        #expect(PermissionPolicy.annotations(for: "reset_app")["destructiveHint"] == .bool(true))
        #expect(PermissionPolicy.annotations(for: "press_home") == [
            "readOnlyHint": .bool(false), "destructiveHint": .bool(false), "idempotentHint": .bool(true),
            "openWorldHint": .bool(true),
        ])
    }

    @Test("an unknown tool is annotated as destructive")
    func unknownToolAnnotations() {
        #expect(PermissionPolicy.annotations(for: "format_disk")["destructiveHint"] == .bool(true))
    }
}

// MARK: - Skill Tool Classification

@Suite("PermissionPolicy - Skill Tools")
struct PermissionSkillTests {

    @Test("list_skills is readonly")
    func listSkillsReadonly() {
        #expect(PermissionPolicy.readonlyTools.contains("list_skills"))
        #expect(!PermissionPolicy.mutatingTools.contains("list_skills"))
    }

    @Test("get_skill is readonly")
    func getSkillReadonly() {
        #expect(PermissionPolicy.readonlyTools.contains("get_skill"))
        #expect(!PermissionPolicy.mutatingTools.contains("get_skill"))
    }

    @Test("skill tools are always allowed without config")
    func skillToolsAlwaysAllowed() {
        let policy = PermissionPolicy(skipPermissions: false, config: nil)
        #expect(policy.checkTool("list_skills") == .allowed)
        #expect(policy.checkTool("get_skill") == .allowed)
    }

    @Test("skill tools are always visible")
    func skillToolsAlwaysVisible() {
        let policy = PermissionPolicy(skipPermissions: false, config: nil)
        #expect(policy.isToolVisible("list_skills") == true)
        #expect(policy.isToolVisible("get_skill") == true)
    }
}

// MARK: - Target Tool Classification

@Suite("PermissionPolicy - Target Tools")
struct PermissionTargetTests {

    @Test("list_targets is readonly")
    func listTargetsReadonly() {
        #expect(PermissionPolicy.readonlyTools.contains("list_targets"))
        #expect(!PermissionPolicy.mutatingTools.contains("list_targets"))
    }

    @Test("switch_target is mutating")
    func switchTargetMutating() {
        #expect(PermissionPolicy.mutatingTools.contains("switch_target"))
        #expect(!PermissionPolicy.readonlyTools.contains("switch_target"))
    }

    @Test("list_targets is always allowed without config")
    func listTargetsAlwaysAllowed() {
        let policy = PermissionPolicy(skipPermissions: false, config: nil)
        #expect(policy.checkTool("list_targets") == .allowed)
    }

    @Test("list_targets is always visible")
    func listTargetsAlwaysVisible() {
        let policy = PermissionPolicy(skipPermissions: false, config: nil)
        #expect(policy.isToolVisible("list_targets") == true)
    }

    @Test("switch_target is denied by default")
    func switchTargetDeniedByDefault() {
        let policy = PermissionPolicy(skipPermissions: false, config: nil)
        if case .denied = policy.checkTool("switch_target") {
            // expected
        } else {
            Issue.record("switch_target should be denied without config")
        }
    }

    @Test("switch_target is not visible by default")
    func switchTargetNotVisibleByDefault() {
        let policy = PermissionPolicy(skipPermissions: false, config: nil)
        #expect(policy.isToolVisible("switch_target") == false)
    }
}

// MARK: - Fail-Closed Defaults

@Suite("PermissionPolicy - Fail-Closed")
struct PermissionFailClosedTests {

    let policy = PermissionPolicy(skipPermissions: false, config: nil)

    @Test("readonly tools are always allowed")
    func readonlyAllowed() {
        for tool in PermissionPolicy.readonlyTools {
            #expect(policy.checkTool(tool) == .allowed, "\(tool) should be allowed")
        }
    }

    @Test("mutating tools are denied by default")
    func mutatingDenied() {
        for tool in PermissionPolicy.mutatingTools {
            if case .denied = policy.checkTool(tool) {
                // expected
            } else {
                Issue.record("\(tool) should be denied without config")
            }
        }
    }

    @Test("readonly tools are visible")
    func readonlyVisible() {
        for tool in PermissionPolicy.readonlyTools {
            #expect(policy.isToolVisible(tool) == true, "\(tool) should be visible")
        }
    }

    @Test("mutating tools are not visible")
    func mutatingNotVisible() {
        for tool in PermissionPolicy.mutatingTools {
            #expect(policy.isToolVisible(tool) == false, "\(tool) should not be visible")
        }
    }
}

// MARK: - Skip Permissions

@Suite("PermissionPolicy - Skip Permissions")
struct PermissionSkipTests {

    let policy = PermissionPolicy(skipPermissions: true, config: nil)

    @Test("all tools allowed when skip-permissions is on")
    func allToolsAllowed() {
        let allTools = PermissionPolicy.readonlyTools.union(PermissionPolicy.mutatingTools)
        for tool in allTools {
            #expect(policy.checkTool(tool) == .allowed, "\(tool) should be allowed with skip-permissions")
        }
    }

    @Test("all tools visible when skip-permissions is on")
    func allToolsVisible() {
        let allTools = PermissionPolicy.readonlyTools.union(PermissionPolicy.mutatingTools)
        for tool in allTools {
            #expect(policy.isToolVisible(tool) == true, "\(tool) should be visible with skip-permissions")
        }
    }
}

// MARK: - Allow List

@Suite("PermissionPolicy - Allow List")
struct PermissionAllowTests {

    @Test("tools in allow list are permitted")
    func allowedToolsPermitted() {
        let config = PermissionConfig(allow: ["tap", "swipe"])
        let policy = PermissionPolicy(skipPermissions: false, config: config)

        #expect(policy.checkTool("tap") == .allowed)
        #expect(policy.checkTool("swipe") == .allowed)
    }

    @Test("tools not in allow list are denied")
    func unlistedToolsDenied() {
        let config = PermissionConfig(allow: ["tap"])
        let policy = PermissionPolicy(skipPermissions: false, config: config)

        if case .denied = policy.checkTool("swipe") {
            // expected
        } else {
            Issue.record("swipe should be denied when not in allow list")
        }
    }

    @Test("readonly tools still allowed even when not in allow list")
    func readonlyAlwaysAllowed() {
        let config = PermissionConfig(allow: ["tap"])
        let policy = PermissionPolicy(skipPermissions: false, config: config)

        #expect(policy.checkTool("screenshot") == .allowed)
        #expect(policy.checkTool("status") == .allowed)
    }

    @Test("the deny list switches off a readonly tool and hides it")
    func denyListSwitchesOffReadonlyTool() {
        let config = PermissionConfig(allow: ["*"], deny: ["start_recording"])
        let policy = PermissionPolicy(skipPermissions: false, config: config)

        guard case .denied(let reason) = policy.checkTool("start_recording") else {
            Issue.record("start_recording should be denied when the deny list names it")
            return
        }
        #expect(reason.contains("deny list"))
        #expect(!policy.isToolVisible("start_recording"))
        #expect(policy.checkTool("screenshot") == .allowed, "other readonly tools stay allowed")
        #expect(policy.isToolVisible("screenshot"))
    }

    @Test("skip mode still allows a readonly tool the deny list names")
    func skipModeIgnoresDenyForReadonly() {
        let config = PermissionConfig(deny: ["start_recording"])
        let policy = PermissionPolicy(skipPermissions: true, config: config)
        #expect(policy.checkTool("start_recording") == .allowed)
    }

    @Test("wildcard allow permits all mutating tools")
    func wildcardAllowAll() {
        let config = PermissionConfig(allow: ["*"])
        let policy = PermissionPolicy(skipPermissions: false, config: config)

        for tool in PermissionPolicy.mutatingTools {
            #expect(policy.checkTool(tool) == .allowed, "\(tool) should be allowed with wildcard")
        }
    }

    @Test("wildcard allow makes all tools visible")
    func wildcardAllVisible() {
        let config = PermissionConfig(allow: ["*"])
        let policy = PermissionPolicy(skipPermissions: false, config: config)

        let allTools = PermissionPolicy.readonlyTools.union(PermissionPolicy.mutatingTools)
        for tool in allTools {
            #expect(policy.isToolVisible(tool) == true, "\(tool) should be visible with wildcard")
        }
    }

    @Test("wildcard allow still respects deny list")
    func wildcardWithDeny() {
        let config = PermissionConfig(allow: ["*"], deny: ["shake"])
        let policy = PermissionPolicy(skipPermissions: false, config: config)

        #expect(policy.checkTool("tap") == .allowed)
        if case .denied = policy.checkTool("shake") {
            // expected: deny overrides wildcard
        } else {
            Issue.record("deny should override wildcard for shake")
        }
    }

    @Test("allowed mutating tools are visible")
    func allowedToolsVisible() {
        let config = PermissionConfig(allow: ["tap", "type_text"])
        let policy = PermissionPolicy(skipPermissions: false, config: config)

        #expect(policy.isToolVisible("tap") == true)
        #expect(policy.isToolVisible("type_text") == true)
        #expect(policy.isToolVisible("swipe") == false)
    }
}

// MARK: - Deny List

@Suite("PermissionPolicy - Deny List")
struct PermissionDenyTests {

    @Test("tools in deny list are blocked")
    func denyBlocksTools() {
        let config = PermissionConfig(allow: ["tap", "shake"], deny: ["shake"])
        let policy = PermissionPolicy(skipPermissions: false, config: config)

        if case .denied = policy.checkTool("shake") {
            // expected: deny overrides allow
        } else {
            Issue.record("shake should be denied when in deny list")
        }
    }

    @Test("deny overrides allow")
    func denyOverridesAllow() {
        let config = PermissionConfig(allow: ["tap", "swipe"], deny: ["tap"])
        let policy = PermissionPolicy(skipPermissions: false, config: config)

        if case .denied = policy.checkTool("tap") {
            // expected
        } else {
            Issue.record("deny should override allow for tap")
        }
        #expect(policy.checkTool("swipe") == .allowed)
    }

    @Test("readonly tools can be denied")
    func readonlyCanBeDenied() {
        let config = PermissionConfig(deny: ["screenshot", "status"])
        let policy = PermissionPolicy(skipPermissions: false, config: config)

        #expect(policy.checkTool("screenshot") != .allowed)
        #expect(policy.checkTool("status") != .allowed)
        #expect(policy.checkTool("describe_screen") == .allowed)
    }
}

// MARK: - Case Sensitivity

@Suite("PermissionPolicy - Case Sensitivity")
struct PermissionCaseTests {

    @Test("allow list is case-insensitive")
    func allowCaseInsensitive() {
        let config = PermissionConfig(allow: ["TAP", "Swipe"])
        let policy = PermissionPolicy(skipPermissions: false, config: config)

        #expect(policy.checkTool("tap") == .allowed)
        #expect(policy.checkTool("SWIPE") == .allowed)
        #expect(policy.checkTool("Tap") == .allowed)
    }

    @Test("deny list is case-insensitive")
    func denyCaseInsensitive() {
        let config = PermissionConfig(allow: ["tap"], deny: ["TAP"])
        let policy = PermissionPolicy(skipPermissions: false, config: config)

        if case .denied = policy.checkTool("tap") {
            // expected
        } else {
            Issue.record("case-insensitive deny should block tap")
        }
    }

    @Test("app blocklist is case-insensitive")
    func appBlockCaseInsensitive() {
        let config = PermissionConfig(blockedApps: ["Wallet"])
        let policy = PermissionPolicy(skipPermissions: false, config: config)

        if case .denied = policy.checkAppLaunch("wallet") {
            // expected
        } else {
            Issue.record("blockedApps should be case-insensitive")
        }

        if case .denied = policy.checkAppLaunch("WALLET") {
            // expected
        } else {
            Issue.record("blockedApps should be case-insensitive for WALLET")
        }
    }

    @Test("a blocked app's other spellings are blocked too", arguments: [
        "Wallet ", "Wället", "\u{2068}Wallet\u{2069}", "Wal-let", "W A L L E T",
    ])
    func appBlockSpellings(spelling: String) {
        let policy = PermissionPolicy(skipPermissions: false, config: PermissionConfig(blockedApps: ["Wallet"]))
        guard case .denied = policy.checkAppLaunch(spelling) else {
            Issue.record("'\(spelling)' opens Wallet, so it must be blocked")
            return
        }
    }

    @Test("another app is not blocked by a blocked app's name")
    func appBlockOtherApp() {
        let policy = PermissionPolicy(skipPermissions: false, config: PermissionConfig(blockedApps: ["Wallet"]))
        #expect(policy.checkAppLaunch("Wallpaper") == .allowed)
    }

    @Test("a deep link is refused while apps are restricted, a web page is not")
    func urlOpenWhileRestricted() {
        let restricted = PermissionPolicy(skipPermissions: false, config: PermissionConfig(blockedApps: ["Venmo"]))
        #expect(restricted.checkURLOpen("https://example.com") == .allowed)
        #expect(restricted.checkURLOpen("HTTP://example.com") == .allowed)
        guard case .denied(let reason) = restricted.checkURLOpen("venmo://paycharge?amount=5") else {
            Issue.record("a deep link opens an app the lists cannot name")
            return
        }
        #expect(reason.contains("launch_app"))
        // A deep link a URL parser refuses still opens its app from Safari.
        for link in ["venmo://pay?note=a b", " Venmo://x", "venmo:pay"] {
            guard case .denied = restricted.checkURLOpen(link) else {
                Issue.record("'\(link)' is a deep link, so it is refused")
                continue
            }
        }
        // No scheme: Safari reads it as an address or a search, and stays open.
        for text in ["example.com/path", "what time is it", "%zz"] {
            #expect(restricted.checkURLOpen(text) == .allowed, "\(text)")
        }
    }

    @Test("any URL opens when no app is restricted")
    func urlOpenUnrestricted() {
        let open = PermissionPolicy(skipPermissions: false, config: PermissionConfig(blockedApps: []))
        #expect(open.checkURLOpen("venmo://paycharge") == .allowed)
    }
}
