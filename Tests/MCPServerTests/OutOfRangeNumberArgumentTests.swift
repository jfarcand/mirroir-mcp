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
// ABOUTME: Tests that a number no integer or wait can hold is answered by a tool, not by a crash of the server.
// ABOUTME: Covers swipe's reply and measure's max_seconds; uses StubInput and StubDescriber for the phone.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class OutOfRangeNumberArgumentTests: XCTestCase {

    /// More than any `Int` holds: converting it with `Int(_:)` traps.
    private let beyondInt = 1e19

    private var input: StubInput!
    private var describer: StubDescriber!

    override func setUp() {
        super.setUp()
        input = StubInput()
        describer = StubDescriber()
        describer.describeResult = ScreenDescriber.DescribeResult(
            elements: [TapPoint(text: "Search", tapX: 200, tapY: 840, confidence: 0.99)],
            screenshotBase64: "")
    }

    private func makeServer() -> MCPServer {
        let policy = PermissionPolicy(skipPermissions: true, config: nil)
        let server = MCPServer(policy: policy, transport: .stdio)
        let registry = makeTestRegistry(
            bridge: StubBridge(), input: input, describer: describer, ocrDescriber: describer)
        MirroirMCP.registerInputTools(server: server, registry: registry, policy: policy)
        MirroirMCP.registerMeasureTools(server: server, registry: registry, policy: policy)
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

    // MARK: - swipe

    /// The reply names the points as given; whether they are on the screen is
    /// the input layer's to refuse, which the stub here does not.
    func testSwipeAnswersAPointNoIntegerHolds() {
        let result = call(makeServer(), "swipe", [
            "from_x": .number(beyondInt), "from_y": .number(300),
            "to_x": .number(200), "to_y": .number(100),
        ])
        XCTAssertTrue(result.text.contains("10000000000000000000"), result.text)
    }

    // MARK: - measure

    private func measure(maxSeconds: Double) -> [String: JSONValue] {
        ["action": .string("tap:Search"), "until": .string("Search"), "max_seconds": .number(maxSeconds)]
    }

    func testMeasureRefusesANegativeMaxBeforeItsAction() {
        let result = call(makeServer(), "measure", measure(maxSeconds: -1))
        XCTAssertTrue(result.isError, result.text)
        XCTAssertTrue(result.text.contains("max_seconds"), result.text)
        XCTAssertTrue(input.tapCalls.isEmpty, "nothing reached the phone")
    }

    func testMeasureRefusesAMaxNoWaitCanLastBeforeItsAction() {
        let result = call(makeServer(), "measure", measure(maxSeconds: beyondInt))
        XCTAssertTrue(result.isError, result.text)
        XCTAssertTrue(result.text.contains("max_seconds"), result.text)
        XCTAssertTrue(input.tapCalls.isEmpty, "nothing reached the phone")
    }

    // MARK: - the wait a measure counts

    func testAWaitIsCountedInTwoReadsASecond() {
        XCTAssertEqual(MeasureBudget.polls(forSeconds: 15), 30)
        XCTAssertEqual(MeasureBudget.polls(forSeconds: 0.9), 1)
        XCTAssertEqual(MeasureBudget.polls(forSeconds: 0), 0)
    }

    func testALengthNoWaitCanHaveHasNoCount() {
        XCTAssertNil(MeasureBudget.polls(forSeconds: -1))
        XCTAssertNil(MeasureBudget.polls(forSeconds: beyondInt))
        XCTAssertNil(MeasureBudget.polls(forSeconds: .infinity))
        XCTAssertNil(MeasureBudget.polls(forSeconds: .nan))
    }

    func testMeasureStillTakesAMaxOfZero() {
        let result = call(makeServer(), "measure", measure(maxSeconds: 0))
        XCTAssertTrue(result.isError, result.text)
        XCTAssertTrue(result.text.contains("timed out"), result.text)
        XCTAssertEqual(input.tapCalls.count, 1, "the action ran, then no read was allowed")
    }
}
