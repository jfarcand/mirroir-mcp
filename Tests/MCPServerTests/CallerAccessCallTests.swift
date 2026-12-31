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
// ABOUTME: Two connected apps with different rules on one server, driven through the HTTP endpoint with their tokens.
// ABOUTME: Each call obeys the rules of the token it came with, as they are when it runs.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class CallerAccessCallTests: TwoClientServerCase {

    private let search: [String: JSONValue] = ["x": .number(200), "y": .number(400)]

    func testEachAppHasItsOwnRulesAndAChangeAppliesToTheNextCall() throws {
        verifier.setRules(.lookOnly, for: "grant-bob")
        XCTAssertTrue(try call("tap", search, bearer: bob).contains("look at the screen only"))
        XCTAssertTrue(input.tapCalls.isEmpty)
        XCTAssertTrue(try call("describe_screen", ["omit_screenshot": .bool(true)], bearer: bob).contains("Search"))
        _ = try call("tap", search, bearer: alice)
        XCTAssertEqual(input.tapCalls.count, 1)
        verifier.setRules(.everything, for: "grant-bob")
        _ = try call("tap", search, bearer: bob)
        XCTAssertEqual(input.tapCalls.count, 2)
    }

    func testLookOnlyRefusesEveryToolThatDoesMoreThanLook() throws {
        verifier.setRules(.lookOnly, for: "grant-bob")
        let list = server.handleRequest(JSONRPCRequest(jsonrpc: "2.0", id: .number(1), method: "tools/list", params: nil))
        guard case .object(let result)? = list?.result, case .array(let tools)? = result["tools"] else {
            return XCTFail("no tool list")
        }
        let names = tools.compactMap { tool -> String? in
            guard case .object(let fields) = tool else { return nil }
            return fields["name"]?.asString()
        }
        XCTAssertTrue(PermissionPolicy.mutatingTools.isSubset(of: names), "every tool is registered here")
        let looks: Set<String> = ["screenshot", "describe_screen", "classify_screen", "get_orientation", "status",
                                  "check_health", "list_targets", "list_skills", "get_skill"]
        for name in names where !looks.contains(name) {
            let reply = try call(name, [:], bearer: bob)
            XCTAssertTrue(reply.contains("'\(name)' was refused"), "\(name): \(reply)")
        }
        XCTAssertTrue(looks.isDisjoint(with: PermissionPolicy.mutatingTools))
    }

    func testAReadThatScrollsIsInput() throws {
        verifier.setRules(.lookOnly, for: "grant-bob")
        let reply = try call("describe_screen", ["scroll": .bool(true)], bearer: bob)
        XCTAssertTrue(reply.contains("was refused"), reply)
        XCTAssertTrue(input.swipeCalls.isEmpty)
    }

    func testAShortcutAndAStepAreCheckedAsWhatTheyDo() throws {
        verifier.setRules(.chosen, for: "grant-bob")
        let key = try call("press_key", ["key": .string("3"), "modifiers": .array([.string("command")])], bearer: bob)
        XCTAssertTrue(key.contains("'spotlight' was refused"), key)
        let launch = try call("run_steps", ["steps": .array([.string("tap: Search"), .string("launch: App Store")])],
                              bearer: bob)
        XCTAssertTrue(launch.contains("keeps it closed"), launch)
        XCTAssertTrue(input.launchAppCalls.isEmpty)
        XCTAssertTrue(input.tapCalls.isEmpty, "nothing runs when a step is refused")
    }

    func testARunStopsAtTheNextStepWhenItsAppLosesAccess() throws {
        let policy = PermissionPolicy(skipPermissions: true, config: nil, drivingSource: { nil })
        let ctx = try XCTUnwrap(registry.resolve(nil))
        let executor = InlineStepRunner.executor(for: ctx, registry: registry)
        func step() -> StepResult {
            InlineStepRunner.runStep(.pressKey(keyName: "a", modifiers: []), index: 0, executor: executor, policy: policy)
        }
        XCTAssertEqual(CallerScope.$rules.withValue({ .chosen }, operation: step).status, .passed)
        let stopped = CallerScope.$rules.withValue({ .lookOnly }, operation: step)
        XCTAssertEqual(stopped.status, .failed)
        XCTAssertTrue(stopped.message?.contains("look at the screen only") == true)
    }

    func testOnlyAnAppWithEverythingReachesAnotherTarget() {
        XCTAssertNil(TargetRegistry.otherTargetRefusal("mac"), "the owner")
        CallerScope.$rules.withValue({ .everything }) { XCTAssertNil(TargetRegistry.otherTargetRefusal("mac")) }
        for rules in [CallerRules.lookOnly, .chosen] {
            CallerScope.$rules.withValue({ rules }) { XCTAssertNotNil(TargetRegistry.otherTargetRefusal("mac")) }
        }
    }
}

/// Calls under way on a target whose input checks its caller, as the iPhone's does.
final class CallerWithdrawnMidCallTests: TwoClientServerCase {

    override func makeRegistry(input: StubInput, describer: StubDescriber) -> TargetRegistry {
        let bridge = StubBridge()
        let checked = CallerInput(wrapping: input, bridge: bridge, describer: describer)
        return TargetRegistry(targets: ["iphone": TargetContext(
            name: "iphone", targetType: "iphone-mirroring", bundleID: nil, bridge: bridge, input: checked,
            capture: StubCapture(), describer: describer, recorder: StubRecorder())], defaultName: "iphone")
    }

    func testAScrollUnderWayStopsAtTheNextSwipe() throws {
        let input = try XCTUnwrap(self.input)
        let call = MCPCallControl(caller: "g", callerRules: { input.swipeCalls.isEmpty ? .everything : .removed })
        let request = JSONRPCRequest(jsonrpc: "2.0", id: .number(1), method: "tools/call", params: .object([
            "name": .string("scroll_to"),
            "arguments": .object(["label": .string("Nowhere"), "max_scrolls": .number(5)]),
        ]))
        let reply = try XCTUnwrap(server.handleRequest(request, call: call))
        XCTAssertEqual(input.swipeCalls.count, 1)
        XCTAssertTrue("\(reply)".contains("withdrew this app"), "\(reply)")
    }
}
