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
// ABOUTME: Tests that measure and reset_app pass the permission checks the same steps pass in run_steps.
// ABOUTME: Uses StubInput and StubDescriber for the phone; the permission policy is the real one.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class MeasureAndResetAppPolicyTests: XCTestCase {

    private var input: StubInput!
    private var describer: StubDescriber!

    override func setUp() {
        super.setUp()
        input = StubInput()
        describer = StubDescriber()
        describer.describeResult = ScreenDescriber.DescribeResult(
            elements: [TapPoint(text: "Search", tapX: 200, tapY: 840, confidence: 0.99),
                       TapPoint(text: "Today", tapX: 60, tapY: 840, confidence: 0.99)],
            screenshotBase64: "")
    }

    private func makeServer(policy: PermissionPolicy) -> MCPServer {
        let server = MCPServer(policy: policy, transport: .stdio)
        let registry = makeTestRegistry(
            bridge: StubBridge(), input: input, describer: describer, ocrDescriber: describer)
        MirroirMCP.registerMeasureTools(server: server, registry: registry, policy: policy)
        MirroirMCP.registerAppManagementTools(server: server, registry: registry, policy: policy)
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

    private func policy(allow: [String], blockedApps: [String] = []) -> PermissionPolicy {
        PermissionPolicy(skipPermissions: false,
                         config: PermissionConfig(allow: allow, blockedApps: blockedApps))
    }

    private func measure(_ action: String, until: String = "Search") -> [String: JSONValue] {
        ["action": .string(action), "until": .string(until)]
    }

    // MARK: - measure

    func testMeasureDoesNotLaunchABlockedApp() {
        let server = makeServer(policy: policy(allow: ["*"], blockedApps: ["Wallet"]))
        let result = call(server, "measure", measure("launch:Wallet"))
        XCTAssertTrue(result.isError, result.text)
        XCTAssertTrue(result.text.contains("blocked"), result.text)
        XCTAssertEqual(input.launchAppCalls, [], "nothing reached the phone")
    }

    /// A blocked app is matched whatever its case, as launch_app matches it.
    func testMeasureDoesNotLaunchABlockedAppSpelledInAnotherCase() {
        let server = makeServer(policy: policy(allow: ["*"], blockedApps: ["Wallet"]))
        let result = call(server, "measure", measure(" launch : wallet "))
        XCTAssertTrue(result.isError, result.text)
        XCTAssertEqual(input.launchAppCalls, [])
    }

    func testMeasureLaunchNeedsTheLaunchPermission() {
        let server = makeServer(policy: policy(allow: ["measure"]))
        let result = call(server, "measure", measure("launch:Weather"))
        XCTAssertTrue(result.isError, result.text)
        XCTAssertTrue(result.text.contains("launch_app"), result.text)
        XCTAssertEqual(input.launchAppCalls, [])
    }

    func testMeasureTapNeedsTheTapPermission() {
        let server = makeServer(policy: policy(allow: ["measure"]))
        let result = call(server, "measure", measure("tap:Search"))
        XCTAssertTrue(result.isError, result.text)
        XCTAssertTrue(result.text.contains("tap"), result.text)
        XCTAssertTrue(input.tapCalls.isEmpty, "nothing reached the phone")
    }

    func testMeasurePressKeyNeedsThePressKeyPermission() {
        let server = makeServer(policy: policy(allow: ["measure"]))
        let result = call(server, "measure", measure("press_key:return"))
        XCTAssertTrue(result.isError, result.text)
        XCTAssertTrue(result.text.contains("press_key"), result.text)
        XCTAssertEqual(input.keyboardLog, [])
    }

    /// A tap that would open a blocked app from the Home Screen is refused,
    /// as the same tap is by the tap tool and by run_steps.
    func testMeasureDoesNotTapABlockedAppsIcon() {
        describer.describeResult = ScreenDescriber.DescribeResult(
            elements: [TapPoint(text: "Horloge", tapX: 263, tapY: 289, confidence: 0.9),
                       TapPoint(text: "Réglages", tapX: 263, tapY: 394, confidence: 0.9),
                       TapPoint(text: "Q Rechercher", tapX: 215, tapY: 784, confidence: 0.9)],
            screenshotBase64: "")
        let server = makeServer(policy: policy(allow: ["*"], blockedApps: ["Réglages"]))
        let result = call(server, "measure", measure("tap:Réglages", until: "Général"))
        XCTAssertTrue(result.isError, result.text)
        XCTAssertTrue(result.text.contains("'Réglages' icon"), result.text)
        XCTAssertTrue(input.tapCalls.isEmpty)
    }

    func testMeasureStillRunsAnAllowedAction() {
        let server = makeServer(policy: policy(allow: ["measure", "tap"], blockedApps: ["Wallet"]))
        let result = call(server, "measure", measure("tap:Search"))
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("measure: "), result.text)
        XCTAssertEqual(input.tapCalls.map(\.x), [200])
    }

    func testMeasureStillLaunchesAnAllowedApp() {
        let server = makeServer(policy: policy(allow: ["*"], blockedApps: ["Wallet"]))
        let result = call(server, "measure", measure("launch:Weather"))
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(input.launchAppCalls, ["Weather"])
    }

    func testMeasureStillRefusesAnActionItDoesNotKnow() {
        let server = makeServer(policy: policy(allow: ["*"]))
        let unknown = call(server, "measure", measure("swipe:up"))
        XCTAssertTrue(unknown.isError)
        XCTAssertTrue(unknown.text.contains("Unknown action type: 'swipe'"), unknown.text)
        let malformed = call(server, "measure", measure("tap Search"))
        XCTAssertTrue(malformed.isError)
        XCTAssertTrue(malformed.text.contains("Invalid action format"), malformed.text)
    }

    /// The tool runs the measure step itself, so a measured tap in run_steps
    /// is checked for a blocked app's icon exactly as the tool's is.
    func testAMeasureStepInRunStepsDoesNotTapABlockedAppsIcon() {
        describer.describeResult = ScreenDescriber.DescribeResult(
            elements: [TapPoint(text: "Horloge", tapX: 263, tapY: 289, confidence: 0.9),
                       TapPoint(text: "Réglages", tapX: 263, tapY: 394, confidence: 0.9),
                       TapPoint(text: "Q Rechercher", tapX: 215, tapY: 784, confidence: 0.9)],
            screenshotBase64: "")
        let blocking = policy(allow: ["*"], blockedApps: ["Réglages"])
        let registry = makeTestRegistry(
            bridge: StubBridge(), input: input, describer: describer, ocrDescriber: describer)
        let executor = InlineStepRunner.executor(for: registry.activeTarget, registry: registry)
        let step = SkillStep.measure(name: "open", action: .tap(label: "Réglages"),
                                     until: "Général", maxSeconds: 1)
        let report = InlineStepRunner.run([step], executor: executor, policy: blocking)
        XCTAssertTrue(report.failed, report.text)
        XCTAssertTrue(report.text.contains("'Réglages' icon"), report.text)
        XCTAssertTrue(input.tapCalls.isEmpty)
    }

    /// A cancel ends the wait at its next read and names the measurement.
    func testACancelledMeasureStopsWaiting() {
        let registry = makeTestRegistry(
            bridge: StubBridge(), input: input, describer: describer, ocrDescriber: describer)
        let call = MCPCallControl()
        call.cancel(reason: "test")
        let step = SkillStep.measure(name: "search", action: .tap(label: "Search"),
                                     until: "Results", maxSeconds: 5)
        let result = MeasureCall.run(step, ctx: registry.activeTarget, registry: registry,
                                     policy: policy(allow: ["*"]), call: call)
        guard case .text(let text) = result.content.first else { return XCTFail("no reply") }
        XCTAssertTrue(result.isError, text)
        XCTAssertEqual(text, "search: \(StepExecutor.cancelledMessage)")
    }

    // MARK: - reset_app

    /// reset_app opens the app to bring its card to the centre, so a blocked
    /// app is refused before anything is sent.
    func testResetAppDoesNotOpenABlockedApp() {
        let server = makeServer(policy: policy(allow: ["*"], blockedApps: ["Wallet"]))
        let result = call(server, "reset_app", ["name": .string("wallet")])
        XCTAssertTrue(result.isError, result.text)
        XCTAssertTrue(result.text.contains("blocked"), result.text)
        XCTAssertEqual(input.launchAppCalls, [], "nothing reached the phone")
    }
}
