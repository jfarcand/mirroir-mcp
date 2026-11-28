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
// ABOUTME: Tests for tapping one of several elements with the same text: tap(text:, index:) and "tap: Edit [2]".
// ABOUTME: Covers the label suffix, the matcher's choice, the tool argument and the failure when too few match.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class TapOccurrenceTests: XCTestCase {

    private var input: StubInput!
    private var describer: StubDescriber!

    /// Two "Edit" buttons, one above the other, and an "Edit Profile" row.
    override func setUp() {
        super.setUp()
        input = StubInput()
        describer = StubDescriber()
        describer.describeResult = ScreenDescriber.DescribeResult(
            elements: [TapPoint(text: "Edit", tapX: 300, tapY: 120, confidence: 0.99),
                       TapPoint(text: "Edit Profile", tapX: 150, tapY: 300, confidence: 0.99),
                       TapPoint(text: "Edit", tapX: 300, tapY: 480, confidence: 0.99)],
            screenshotBase64: "")
    }

    private func makeServer() -> MCPServer {
        let policy = PermissionPolicy(skipPermissions: true, config: nil)
        let server = MCPServer(policy: policy, transport: .stdio)
        let registry = makeTestRegistry(bridge: StubBridge(), input: input, describer: describer)
        MirroirMCP.registerRunStepsTools(server: server, registry: registry, policy: policy)
        MirroirMCP.registerTapTools(server: server, registry: registry, policy: policy)
        return server
    }

    private func call(_ tool: String, _ args: [String: JSONValue]) -> (text: String, isError: Bool) {
        let request = JSONRPCRequest(
            jsonrpc: "2.0", id: .number(1), method: "tools/call",
            params: .object(["name": .string(tool), "arguments": .object(args)]))
        guard let response = makeServer().handleRequest(request),
              case .object(let result) = response.result,
              case .array(let content) = result["content"],
              case .object(let first) = content.first,
              case .string(let text) = first["text"] else { return ("", false) }
        if case .bool(let isError) = result["isError"] { return (text, isError) }
        return (text, false)
    }

    // MARK: - The label suffix

    func testParseReadsTheSuffix() {
        let parsed = TapStepOccurrence.parse("Edit [2]")
        XCTAssertEqual(parsed?.label, "Edit")
        XCTAssertEqual(parsed?.occurrence, 2)
    }

    func testParseLeavesOrdinaryTextAlone() {
        for text in ["Edit", "Edit[2]", "Edit [0]", "Edit [-1]", "Edit [x]", "Edit []", " [2]",
                     "[2]", "Edit [2] now", "Edit [２]"] {
            XCTAssertNil(TapStepOccurrence.parse(text), text)
        }
    }

    func testFormatKeepsTheFirstOccurrenceBare() {
        XCTAssertEqual(TapStepOccurrence.format(label: "Edit", occurrence: 1), "Edit")
        XCTAssertEqual(TapStepOccurrence.format(label: "Edit", occurrence: 3), "Edit [3]")
        let parsed = TapStepOccurrence.parse(TapStepOccurrence.format(label: "Track [1]", occurrence: 2))
        XCTAssertEqual(parsed?.label, "Track [1]")
        XCTAssertEqual(parsed?.occurrence, 2)
    }

    // MARK: - The matcher

    func testTheSecondExactMatchIsChosenOverASubstringOne() {
        let match = ElementMatcher.findMatch(label: "Edit [2]", in: describer.describeResult!.elements)
        XCTAssertEqual(match?.element.tapY, 480)
        XCTAssertEqual(match?.strategy, .exact)
    }

    func testTooFewMatchesIsNoMatch() {
        XCTAssertNil(ElementMatcher.findMatch(label: "Edit [3]", in: describer.describeResult!.elements))
    }

    func testAnAnchorOverridesTheOccurrence() {
        let match = ElementMatcher.findMatch(label: "Edit [2]", in: describer.describeResult!.elements,
                                             nearestTo: (x: 300, y: 130))
        XCTAssertEqual(match?.element.tapY, 120)
    }

    /// iPhone 16 Home Screen, 2026-11-27: OCR listed one icon row as Horloge,
    /// Livres, Météo, Calendrier. Matches are counted left to right within a
    /// row, so the first and second never trade places between reads.
    func testMatchesAreCountedLeftToRightWithinARow() {
        let row = [TapPoint(text: "Edit", tapX: 260, tapY: 124, confidence: 0.9),
                   TapPoint(text: "Edit", tapX: 53, tapY: 123, confidence: 0.9),
                   TapPoint(text: "Edit", tapX: 150, tapY: 400, confidence: 0.9)]
        XCTAssertEqual(ElementMatcher.findMatch(label: "Edit", in: row)?.element.tapX, 53)
        XCTAssertEqual(ElementMatcher.findMatch(label: "Edit [2]", in: row)?.element.tapX, 260)
        XCTAssertEqual(ElementMatcher.findMatch(label: "Edit [3]", in: row)?.element.tapY, 400)
    }

    /// The suffix is read on every label, so text that itself ends in " [n]"
    /// names that occurrence of the text before it; such text is tapped by its point.
    func testTextEndingInABracketedNumberIsReadAsAnOccurrence() {
        let screen = [TapPoint(text: "Notes [2]", tapX: 100, tapY: 100, confidence: 0.9)]
        XCTAssertNil(ElementMatcher.findMatch(label: "Notes [2]", in: screen),
                     "one element contains \"Notes\", so there is no second one")
        XCTAssertEqual(ElementMatcher.findMatch(label: "Notes", in: screen)?.element.text, "Notes [2]")
    }

    /// A blocked app's icon reached through an index is refused like any other tap on it.
    func testABlockedAppTappedByIndexIsRefused() {
        describer.describeResult = ScreenDescriber.DescribeResult(
            elements: [TapPoint(text: "Horloge", tapX: 120, tapY: 300, confidence: 0.99),
                       TapPoint(text: "Réglages", tapX: 300, tapY: 300, confidence: 0.99),
                       TapPoint(text: "Réglages", tapX: 120, tapY: 500, confidence: 0.99),
                       TapPoint(text: "Q Rechercher", tapX: 205, tapY: 745, confidence: 0.99)],
            screenshotBase64: "")
        let policy = PermissionPolicy(skipPermissions: false,
                                      config: PermissionConfig(allow: ["tap"], blockedApps: ["Réglages"]))
        let server = MCPServer(policy: policy, transport: .stdio)
        let registry = makeTestRegistry(bridge: StubBridge(), input: input, describer: describer)
        MirroirMCP.registerTapTools(server: server, registry: registry, policy: policy)
        let request = JSONRPCRequest(
            jsonrpc: "2.0", id: .number(1), method: "tools/call",
            params: .object(["name": .string("tap"),
                             "arguments": .object(["text": .string("Réglages"), "index": .number(2)])]))
        guard case .object(let result)? = server.handleRequest(request)?.result,
              case .bool(true)? = result["isError"] else { return XCTFail("the tap must be refused") }
        XCTAssertTrue(input.tapCalls.isEmpty)
    }

    // MARK: - The tool and the step grammar

    func testTapIndexTapsTheSecondMatch() {
        let result = call("tap", ["text": .string("Edit"), "index": .number(2)])
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(input.tapCalls.map(\.y), [480])
    }

    func testIndexOneIsTheFirstMatch() {
        let result = call("tap", ["text": .string("Edit"), "index": .number(1)])
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(input.tapCalls.map(\.y), [120])
    }

    func testARunStepNamesTheOccurrence() {
        let result = call("run_steps", ["steps": .array([.string("tap: Edit [2]")])])
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(input.tapCalls.map(\.y), [480])
    }

    func testAnIndexPastTheMatchesFailsAndSaysSo() {
        let result = call("tap", ["text": .string("Edit"), "index": .number(3)])
        XCTAssertTrue(result.isError)
        XCTAssertTrue(input.tapCalls.isEmpty)
        XCTAssertTrue(result.text.contains("Element \"Edit\" does not show 3 times on screen"), result.text)
    }

    func testABadIndexIsRefusedBeforeAnyTap() {
        for bad: JSONValue in [.number(0), .number(1.5), .string("2")] {
            let result = call("tap", ["text": .string("Edit"), "index": bad])
            XCTAssertTrue(result.isError, "\(bad)")
            XCTAssertTrue(result.text.contains("index must be a whole number of at least 1"), result.text)
        }
        XCTAssertTrue(input.tapCalls.isEmpty)
    }

    func testIndexWithCoordinatesIsRefused() {
        let result = call("tap", ["x": .number(10), "y": .number(10), "index": .number(2)])
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.text.contains("index needs text"), result.text)
        XCTAssertTrue(input.tapCalls.isEmpty)
    }
}
