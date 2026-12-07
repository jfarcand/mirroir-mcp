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
// ABOUTME: Tests that run_steps and tap(text:) free a paused session before the guards read the screen.
// ABOUTME: The blocked-app check judges the live screen the tap lands on, never the pause overlay.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class InlineStepRunnerPauseTests: XCTestCase {

    private var bridge: StubBridge!
    private var input: StubInput!

    override func setUp() {
        super.setUp()
        bridge = StubBridge()
        bridge.state = .paused
        input = StubInput()
        input.resumes = bridge
    }

    /// The Home Screen behind the pause shows the icon of an app the policy blocks.
    private func makeServer() -> MCPServer {
        let live = ScreenDescriber.DescribeResult(
            elements: [TapPoint(text: "Horloge", tapX: 263, tapY: 289, confidence: 0.9),
                       TapPoint(text: "Réglages", tapX: 263, tapY: 394, confidence: 0.9),
                       TapPoint(text: "Q Rechercher", tapX: 215, tapY: 784, confidence: 0.9)],
            screenshotBase64: "")
        let policy = PermissionPolicy(skipPermissions: false, config: PermissionConfig(
            allow: ["*"], blockedApps: ["Réglages"]))
        let server = MCPServer(policy: policy, transport: .stdio)
        let describer = StubDescriber()
        describer.describeResult = live
        describer.pausedBy = bridge
        describer.pausedResult = ScreenDescriber.DescribeResult(elements: [
            TapPoint(text: "Connection Paused", tapX: 134, tapY: 300, confidence: 1),
            TapPoint(text: "Resume", tapX: 134, tapY: 400, confidence: 1),
        ], screenshotBase64: "")
        let registry = makeTestRegistry(bridge: bridge, input: input, describer: describer)
        MirroirMCP.registerRunStepsTools(server: server, registry: registry, policy: policy)
        MirroirMCP.registerTapTools(server: server, registry: registry, policy: policy)
        return server
    }

    private func call(_ server: MCPServer, _ tool: String,
                      _ args: [String: JSONValue]) -> (text: String, isError: Bool) {
        let request = JSONRPCRequest(
            jsonrpc: "2.0", id: .number(1), method: "tools/call",
            params: .object(["name": .string(tool), "arguments": .object(args)]))
        guard let response = server.handleRequest(request),
              case .object(let result) = response.result,
              case .array(let content) = result["content"],
              case .object(let first) = content.first,
              case .string(let text) = first["text"] else { return ("", false) }
        if case .bool(let isError) = result["isError"] { return (text, isError) }
        return (text, false)
    }

    /// Found by review of carnet#127's first fix: the guard read the overlay,
    /// passed, and the step then freed the pause and tapped the blocked icon.
    func testTheBlockedAppCheckJudgesTheLiveScreenAfterAPause() {
        let result = call(makeServer(), "tap", ["text": .string("Réglages")])
        XCTAssertTrue(result.isError, result.text)
        XCTAssertTrue(result.text.contains("'Réglages' icon"), result.text)
        XCTAssertEqual(input.ensureConnectedCalls, ["tap"])
        XCTAssertTrue(input.tapCalls.isEmpty)
    }

    func testAnAllowedTapOnAPausedSessionResumesAndTaps() {
        let result = call(makeServer(), "run_steps",
                          ["steps": .array([.string("tap: Horloge")])])
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(bridge.state, .connected)
        XCTAssertEqual(input.tapCalls.count, 1)
    }

    /// A point read on the overlay is not freed here: the pointing input frees
    /// the pause itself and refuses the point (`resumedRefusal`).
    func testAPointTapLeavesThePauseToThePointingInput() {
        _ = call(makeServer(), "run_steps", ["steps": .array([.string("tap: @134,400")])])
        XCTAssertTrue(input.ensureConnectedCalls.isEmpty)
    }
}
