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
// ABOUTME: Tests of the apps the menu bar app connects, in a home of their own with stand-in command line tools.
// ABOUTME: Covers what counts as connected, what is written, what is kept, and settings that must not be touched.

import Foundation
import XCTest
@testable import mirroir_mcp

final class LocalAppsTests: XCTestCase {

    private var root = ""
    private var home: String { root + "/home" }
    private var log: String { root + "/calls" }
    private var command: String { root + "/mirroir.app/Contents/MacOS/mirroir" }

    override func setUpWithError() throws {
        root = NSTemporaryDirectory() + "local-apps-" + UUID().uuidString
        for directory in ["/home", "/bin", "/Applications/Claude.app", "/mirroir.app/Contents/MacOS"] {
            try FileManager.default.createDirectory(atPath: root + directory, withIntermediateDirectories: true)
        }
        try script(at: command, "exit 0")
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(atPath: root) }

    private func script(at path: String, _ body: String) throws {
        try "#!/bin/sh\n\(body)\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }

    /// Stands in for a command line tool: notes its arguments and prints `answer`. The real ones would
    /// change the settings of whoever runs the tests.
    private func tool(_ name: String, answer: String = "", status: Int = 0) throws {
        try answer.write(toFile: root + "/\(name).answer", atomically: true, encoding: .utf8)
        try script(at: root + "/bin/" + name,
                   "echo \"\(name) $*\" >> '\(log)'\ncat '\(root)/\(name).answer'\nexit \(status)")
    }

    private var calls: [String] {
        ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private func apps() -> LocalApps {
        LocalApps(command: command, home: home, toolDirectories: [root + "/bin"], applications: root + "/Applications")
    }

    private func state(_ app: LocalApp) -> LocalAppStatus.State? { apps().all().first { $0.app == app }?.state }

    private func write(_ text: String, to path: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func object(at path: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: Any])
    }

    func testOnlyTheAppsOnThisMacAreListed() throws {
        XCTAssertEqual(apps().all().map(\.app), [.claude])
        try tool("claude")
        try tool("codex", answer: "[]")
        XCTAssertEqual(apps().all().map(\.app), [.claudeCode, .claude, .codex])
    }

    func testWhatAnEntryRunsDecidesAndNotItsName() throws {
        let cases: [(String, LocalAppStatus.State)] = [
            (#"{"mcpServers":{}}"#, .notConnected),
            (#"{"mcpServers":{"phone":{"command":"\#(command)","args":["connect"]}}}"#, .connected),
            (#"{"mcpServers":{"phone":{"command":"npx","args":["-y","mirroir-mcp"]}}}"#, .otherWay),
            (#"{"mcpServers":{"phone":{"url":"https://a.relay.mirroir.dev/mcp"}}}"#, .otherWay),
            (#"{"mcpServers":{"mirroir":{"command":"/gone/mirroir","args":["connect"]}}}"#, .notConnected),
            (#"{"mcpServers":{"other":{"command":"npx","args":["connect"]}}}"#, .notConnected),
            ("not json", .unreadable)]
        for (text, expected) in cases {
            try write(text, to: apps().claudeSettings)
            XCTAssertEqual(state(.claude), expected, text)
        }
    }

    func testCodexIsAskedForItsServersAndOneSwitchedOffStaysOff() throws {
        try tool("codex", answer: #"""
            [{"name":"phone-2","enabled":true,"transport":{"type":"streamable_http","url":"https://a.relay.mirroir.dev/mcp"}}]
            """#)
        XCTAssertEqual(state(.codex), .otherWay)
        try tool("codex", answer: #"[{"name":"mirroir","enabled":false,"transport":{"type":"stdio","command":"\#(command)","args":["connect"]}}]"#)
        XCTAssertEqual(state(.codex), .otherWay)
        try apps().connect(.codex)
        XCTAssertFalse(calls.contains { $0.contains("add") || $0.contains("remove") })
        try tool("codex", answer: "", status: 1)
        XCTAssertEqual(state(.codex), .unreadable)
    }

    func testClaudeCodeAndCodexAreConnectedByTheirOwnTools() throws {
        try tool("claude")
        try tool("codex", answer: "[]")
        try apps().connect(.claudeCode)
        try apps().connect(.codex)
        XCTAssertTrue(calls.contains("claude mcp add --scope user mirroir -- \(command) connect"), "\(calls)")
        XCTAssertTrue(calls.contains("codex mcp add mirroir -- \(command) connect"), "\(calls)")
        XCTAssertFalse(calls.contains { $0.contains("remove") })
    }

    func testAnEntryWhoseBinaryIsGoneIsReplaced() throws {
        try tool("claude")
        try write(#"{"mcpServers":{"mirroir":{"command":"/gone/mirroir","args":["connect"]}}}"#, to: apps().claudeCodeSettings)
        try apps().connect(.claudeCode)
        XCTAssertEqual(calls, ["claude mcp remove --scope user mirroir",
                               "claude mcp add --scope user mirroir -- \(command) connect"])
    }

    func testAnAppConnectedAnotherWayIsLeftAlone() throws {
        try tool("claude")
        let text = #"{"mcpServers":{"mirroir":{"command":"npx","args":["-y","mirroir-mcp"]}}}"#
        try write(text, to: apps().claudeCodeSettings)
        try write(text, to: apps().claudeSettings)
        try apps().connect(.claudeCode)
        try apps().connect(.claude)
        XCTAssertEqual(calls, [])
        XCTAssertEqual(try String(contentsOfFile: apps().claudeSettings, encoding: .utf8), text)
    }

    func testAToolThatRefusesSaysWhy() throws {
        try tool("claude", answer: "no such scope", status: 1)
        XCTAssertThrowsError(try apps().connect(.claudeCode)) {
            XCTAssertEqual($0 as? LocalApps.Failure, .toolFailed("Claude Code", "no such scope"))
        }
    }

    func testClaudesOtherSettingsStayAndTheFileAsItWasIsKept() throws {
        let path = apps().claudeSettings
        let before = #"{"preferences":{"theme":"dark","size":1.5,"on":true},"mcpServers":{"notes":{"command":"/bin/notes"}}}"#
        try write(before, to: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: path)
        try apps().connect(.claude)
        XCTAssertEqual(state(.claude), .connected)
        let after = try object(at: path)
        XCTAssertEqual(after["preferences"] as? NSDictionary, ["theme": "dark", "size": 1.5, "on": true])
        let servers = try XCTUnwrap(after["mcpServers"] as? [String: Any])
        XCTAssertEqual(Set(servers.keys), ["notes", "mirroir"])
        XCTAssertEqual(servers["mirroir"] as? NSDictionary, ["command": command, "args": ["connect"]])
        XCTAssertEqual(try String(contentsOfFile: path + LocalApps.backupSuffix, encoding: .utf8), before)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int, 0o640)
    }

    /// mirroir is also an extension of Claude: with it on, an entry would give Claude every tool twice.
    func testClaudesMirroirExtensionCountsWhileItIsOn() throws {
        let id = "local.mcpb.author.phone"
        try write(#"{"name":"mirroir-mcp","server":{"mcp_config":{"command":"${__dirname}/server/mirroir-mcp","args":[]}}}"#,
                  to: apps().claudeExtensions + "/\(id)/manifest.json")
        XCTAssertEqual(state(.claude), .otherWay)
        try apps().connect(.claude)
        XCTAssertFalse(FileManager.default.fileExists(atPath: apps().claudeSettings))
        try write(#"{"isEnabled":false}"#, to: apps().claudeExtensionSettings + "/\(id).json")
        XCTAssertEqual(state(.claude), .notConnected)
        try apps().connect(.claude)
        XCTAssertEqual(state(.claude), .connected)
    }

    func testClaudeWithNoSettingsYetGetsThem() throws {
        try apps().connect(.claude)
        XCTAssertEqual(state(.claude), .connected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: apps().claudeSettings + LocalApps.backupSuffix))
    }

    func testSettingsThatCannotBeReadAreNotWrittenOver() throws {
        for text in ["{ // a comment\n}", "[1]", #"{"mcpServers":[]}"#] {
            try write(text, to: apps().claudeSettings)
            XCTAssertThrowsError(try apps().connect(.claude), text)
            XCTAssertEqual(try String(contentsOfFile: apps().claudeSettings, encoding: .utf8), text)
        }
    }

    func testSettingsKeptElsewhereByALinkStayALink() throws {
        let path = apps().claudeSettings
        let kept = root + "/dotfiles.json"
        try write("{}", to: kept)
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: kept)
        try apps().connect(.claude)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: path), kept)
        XCTAssertNotNil(try object(at: kept)["mcpServers"])
    }

    func testTheSettingsToCopyRunConnect() throws {
        let text = apps().settingsToCopy
        let servers = try XCTUnwrap((JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])?["mcpServers"] as? [String: Any])
        XCTAssertEqual(servers["mirroir"] as? NSDictionary, ["command": command, "args": ["connect"]])
    }
}
