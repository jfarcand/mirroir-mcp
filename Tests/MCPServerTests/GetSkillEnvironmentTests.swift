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
// ABOUTME: Tests that get_skill and calibrate_component reach this Mac's environment and files only for a local caller.
// ABOUTME: Writes one skill into the throwaway home's global skill folder and reads it over both transports.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class GetSkillEnvironmentTests: XCTestCase {

    private let variable = "MIRROIR_TEST_SKILL_SECRET"
    private let skillName = "get-skill-environment-test"
    private var skillPath: String { PermissionPolicy.globalConfigDir + "/skills/" + skillName + ".md" }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(
            atPath: PermissionPolicy.globalConfigDir + "/skills", withIntermediateDirectories: true)
        try """
            ---
            name: Environment test
            app: Notes
            ---

            Send ${\(variable)} to ${RECIPIENT_NAME_UNSET:-Alice}.
            """.write(toFile: skillPath, atomically: true, encoding: .utf8)
        setenv(variable, "the-server-secret", 1)
    }

    override func tearDownWithError() throws {
        unsetenv(variable)
        try FileManager.default.removeItem(atPath: skillPath)
    }

    private func getSkill(over transport: MCPTransport) -> String {
        let server = MCPServer(policy: PermissionPolicy(skipPermissions: false, config: nil), transport: transport)
        let registry = makeTestRegistry(bridge: StubBridge(), input: StubInput(), describer: StubDescriber())
        MirroirMCP.registerSkillTools(server: server, registry: registry, sessions: PerCaller { CompilationSession() })
        let request = JSONRPCRequest(
            jsonrpc: "2.0", id: .number(1), method: "tools/call",
            params: .object(["name": .string("get_skill"), "arguments": .object(["name": .string(skillName)])]))
        guard let response = server.handleRequest(request),
              case .object(let result) = response.result,
              case .array(let content) = result["content"],
              case .object(let first) = content.first,
              case .string(let text) = first["text"] else { return "" }
        return text
    }

    func testALocalCallerGetsTheEnvironmentFilledIn() {
        let text = getSkill(over: .stdio)
        XCTAssertTrue(text.contains("Send the-server-secret to Alice."), text)
    }

    func testARemoteCallerNeverReadsTheServersEnvironment() {
        let text = getSkill(over: .http)
        XCTAssertFalse(text.contains("the-server-secret"), text)
        XCTAssertTrue(text.contains("Send ${\(variable)} to Alice."), "the default still applies: \(text)")
    }
}

/// calibrate_component reads a file it is given; a remote caller is held to the component folders.
final class CalibrateComponentPathTests: XCTestCase {

    private func calibrate(_ path: String, over transport: MCPTransport) -> String {
        let server = MCPServer(policy: PermissionPolicy(skipPermissions: false, config: nil), transport: transport)
        let registry = makeTestRegistry(bridge: StubBridge(), input: StubInput(), describer: StubDescriber())
        MirroirMCP.registerComponentTools(server: server, registry: registry)
        let request = JSONRPCRequest(
            jsonrpc: "2.0", id: .number(1), method: "tools/call",
            params: .object(["name": .string("calibrate_component"),
                             "arguments": .object(["component_path": .string(path)])]))
        guard let response = server.handleRequest(request),
              case .object(let result) = response.result,
              case .array(let content) = result["content"],
              case .object(let first) = content.first,
              case .string(let text) = first["text"] else { return "" }
        return text
    }

    func testARemoteCallerCannotPointAtAFileOutsideTheComponentFolders() throws {
        let outside = NSTemporaryDirectory() + "calibrate-\(UUID().uuidString).md"
        try "---\nname: probe\n---\n".write(toFile: outside, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: outside) }
        XCTAssertTrue(calibrate(outside, over: .http).contains("inside the component folders"))
        XCTAssertFalse(calibrate(outside, over: .stdio).contains("inside the component folders"),
                       "a local caller may test a draft anywhere")
    }

    func testAFileInsideTheComponentFoldersIsInside() {
        let folder = ComponentLoader.searchPaths()[0]
        XCTAssertTrue(ComponentLoader.isInSearchPaths(folder.appendingPathComponent("row.md")))
        XCTAssertFalse(ComponentLoader.isInSearchPaths(folder.appendingPathComponent("../escape.md")))
    }
}
