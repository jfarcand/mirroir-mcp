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
// ABOUTME: Tests for expect_change on tap, swipe and press_key, and the ScreenChangeWait poll behind it.
// ABOUTME: The screen is a sequence of stubbed reads; the first is the read taken before the action.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class ExpectChangeTests: XCTestCase {

    private var server: MCPServer!
    private var input: StubInput!
    private var describer: StubDescriber!

    override func setUp() {
        super.setUp()
        let policy = PermissionPolicy(skipPermissions: true, config: nil)
        server = MCPServer(policy: policy, transport: .stdio)
        input = StubInput()
        describer = StubDescriber()
        let registry = makeTestRegistry(
            bridge: StubBridge(), input: input, describer: describer, ocrDescriber: describer)
        MirroirMCP.registerInputTools(server: server, registry: registry, policy: policy)
        MirroirMCP.registerTapTools(server: server, registry: registry, policy: policy)
        MirroirMCP.registerPressKeyTool(server: server, registry: registry, policy: policy)
        MirroirMCP.registerRunStepsTools(server: server, registry: registry, policy: policy)
    }

    private func screen(_ texts: String...) -> ScreenDescriber.DescribeResult {
        ScreenDescriber.DescribeResult(
            elements: texts.enumerated().map { index, text in
                TapPoint(text: text, tapX: 200, tapY: Double(300 + 60 * index), confidence: 0.95)
            },
            screenshotBase64: "")
    }

    private func call(_ name: String, _ args: [String: JSONValue]) -> (text: String, isError: Bool) {
        let request = JSONRPCRequest(
            jsonrpc: "2.0", id: .number(1), method: "tools/call",
            params: .object(["name": .string(name), "arguments": .object(args)]))
        guard let response = server.handleRequest(request),
              case .object(let result) = response.result,
              case .array(let content) = result["content"],
              case .object(let first) = content.first,
              case .string(let text) = first["text"] else { return ("", false) }
        if case .bool(let isError) = result["isError"] { return (text, isError) }
        return (text, false)
    }

    private let swipeArgs: [String: JSONValue] = [
        "from_x": .number(200), "from_y": .number(600), "to_x": .number(200), "to_y": .number(200),
    ]

    // MARK: - The run_steps step

    func testARunStepFailsWhenItsActionChangesNothingAndStopsTheRun() {
        describer.describeResult = screen("Timers")
        let reply = call("run_steps", ["steps": .array([.string("expect_change: tap: @100,200"),
                                                       .string("tap: @100,300")])])
        XCTAssertTrue(reply.isError, reply.text)
        XCTAssertTrue(reply.text.contains("still read the same"), reply.text)
        XCTAssertEqual(input.tapCalls.count, 1, "the step after the failed one never runs")
    }

    func testARunStepPassesWhenItsActionChangesTheScreen() {
        describer.describeResults = [screen("Timers"), screen("Start", "Cancel", "Lap")]
        let reply = call("run_steps", ["steps": .array([.string("expect_change: tap: @100,200")])])
        XCTAssertFalse(reply.isError, reply.text)
        XCTAssertTrue(reply.text.contains("the screen changed after"), reply.text)
    }

    // MARK: - The tools

    func testAPointTapThatChangesTheScreenPasses() {
        describer.describeResults = [screen("Timers"), screen("Timers"), screen("Start", "Cancel")]
        let reply = call("tap", ["x": .number(100), "y": .number(200), "expect_change": .bool(true)])
        XCTAssertFalse(reply.isError, reply.text)
        XCTAssertTrue(reply.text.contains("Expected after it: the screen changed after"), reply.text)
        XCTAssertTrue(reply.text.hasSuffix("Screen now: Start Cancel"), reply.text)
        XCTAssertEqual(input.tapCalls.count, 1)
    }

    func testAPointTapThatChangesNothingFailsTheCall() {
        describer.describeResult = screen("Timers")
        let reply = call("tap", ["x": .number(100), "y": .number(200),
                                 "expect_change": .bool(true), "expect_timeout": .number(1)])
        XCTAssertTrue(reply.isError, reply.text)
        XCTAssertTrue(reply.text.contains("the screen still read the same after 1s"), reply.text)
        XCTAssertEqual(input.tapCalls.count, 1, "the tap was sent; only its outcome failed")
    }

    func testATextTapChecksTheChangeAfterTheTapPasses() {
        describer.describeResults = [screen("Search", "Today"), screen("Search", "Today"),
                                     screen("Games", "Apps")]
        let reply = call("tap", ["text": .string("Search"), "expect_change": .bool(true)])
        XCTAssertFalse(reply.isError, reply.text)
        XCTAssertEqual(input.tapCalls.count, 1)
        XCTAssertTrue(reply.text.contains("Expected after it: the screen changed"), reply.text)
    }

    func testASwipeThatChangesTheScreenPasses() {
        describer.describeResults = [screen("Row 1", "Row 2"), screen("Row 9", "Row 10")]
        let reply = call("swipe", swipeArgs.merging(["expect_change": .bool(true)]) { $1 })
        XCTAssertFalse(reply.isError, reply.text)
        XCTAssertEqual(input.swipeCalls.count, 1)
    }

    func testAKeyThatChangesNothingFails() {
        describer.describeResult = screen("Notes")
        let reply = call("press_key", ["key": .string("return"),
                                       "expect_change": .bool(true), "expect_timeout": .number(1)])
        XCTAssertTrue(reply.isError, reply.text)
        XCTAssertTrue(reply.text.hasPrefix("Pressed return"), reply.text)
    }

    func testOnlyTheClockChangingIsNoChange() {
        describer.describeResults = [screen("9:41", "Timers", "Start"), screen("9:42", "Timers", "Start")]
        let reply = call("tap", ["x": .number(100), "y": .number(200),
                                 "expect_change": .bool(true), "expect_timeout": .number(1)])
        XCTAssertTrue(reply.isError, reply.text)
    }

    /// iPhone 16, 2026-11-27: a tap that changed nothing passed, because the
    /// baseline came from the OCR reader and the poll from the reader that
    /// also names detected icons. Both reads must come from the same reader,
    /// and icon placeholders never count as a change.
    func testIconsTheFullReaderAddsAreNoChange() {
        let ocr = StubDescriber()
        ocr.describeResult = screen("Météo", "Rechercher")
        let full = StubDescriber()
        var withIcons = screen("Météo", "Rechercher")
        withIcons = ScreenDescriber.DescribeResult(
            elements: withIcons.elements + [TapPoint(text: CoreMLElementDetector.iconLabel,
                                                     tapX: 40, tapY: 680, confidence: 0.5)],
            screenshotBase64: "")
        full.describeResult = withIcons
        let policy = PermissionPolicy(skipPermissions: true, config: nil)
        let server = MCPServer(policy: policy, transport: .stdio)
        let registry = makeTestRegistry(bridge: StubBridge(), input: input, describer: full, ocrDescriber: ocr)
        MirroirMCP.registerTapTools(server: server, registry: registry, policy: policy)
        self.server = server
        let reply = call("tap", ["x": .number(100), "y": .number(200),
                                 "expect_change": .bool(true), "expect_timeout": .number(1)])
        XCTAssertTrue(reply.isError, "nothing changed but the reader: \(reply.text)")
        XCTAssertTrue(reply.text.contains("still read the same"), reply.text)
    }

    func testIconPlaceholdersAreLeftOutOfTheComparison() {
        let icon = TapPoint(text: CoreMLElementDetector.iconLabel, tapX: 1, tapY: 1, confidence: 0.5)
        XCTAssertEqual(ScreenChangeWait.textElements(screen("Notes").elements + [icon]),
                       screen("Notes").elements)
    }

    /// iPhone 16 Home Screen, 2026-11-27: after a tap on the wallpaper OCR read
    /// the text in one icon's artwork as "DFO" instead of "D-O". That is the same
    /// screen, not a change.
    func testOneWordReadDifferentlyIsNoChange() {
        let home = ["Météo", "Horloge", "Livres", "Calendrier", "Santé", "Instagram", "En forme", "BNC",
                    "Mail", "Localiser", "Snapchat", "LinkedIn", "TikTok", "Messenger", "Strava",
                    "Photos", "Slack", "Muse", "Téléphone", "Connect", "Waze", "WhatsApp", "Rechercher"]
        let before = home + ["D-O"]
        let after = home + ["DFO"]
        let stub = StubDescriber()
        stub.describeResult = screenOf(after)
        let outcome = ScreenChangeWait.run(from: screenOf(before).elements, timeoutSeconds: 0,
                                           describer: stub, isCancelled: { false })
        XCTAssertFalse(outcome.changed, outcome.text)
    }

    func testAnotherScreenIsAChange() {
        let stub = StubDescriber()
        stub.describeResult = screenOf(["Rechercher", "Suggestions Siri", "Applications", "Annuler"])
        let outcome = ScreenChangeWait.run(
            from: screenOf(["Météo", "Horloge", "Livres", "Mail", "Rechercher"]).elements,
            timeoutSeconds: 0, describer: stub, isCancelled: { false })
        XCTAssertTrue(outcome.changed, outcome.text)
    }

    private func screenOf(_ texts: [String]) -> ScreenDescriber.DescribeResult {
        ScreenDescriber.DescribeResult(
            elements: texts.enumerated().map { index, text in
                TapPoint(text: text, tapX: 200, tapY: Double(100 + 20 * index), confidence: 0.95)
            },
            screenshotBase64: "")
    }

    // MARK: - Refusals, before anything is sent

    func testExpectAndExpectChangeTogetherAreRefused() {
        let reply = call("tap", ["x": .number(100), "y": .number(200),
                                 "expect": .string("Start"), "expect_change": .bool(true)])
        XCTAssertTrue(reply.isError)
        XCTAssertTrue(reply.text.contains("not both"), reply.text)
        XCTAssertTrue(input.tapCalls.isEmpty)
    }

    func testAnUnreadableScreenRefusesBeforeTheAction() {
        describer.describeResult = nil
        let reply = call("swipe", swipeArgs.merging(["expect_change": .bool(true)]) { $1 })
        XCTAssertTrue(reply.isError)
        XCTAssertTrue(reply.text.contains("nothing was sent"), reply.text)
        XCTAssertTrue(input.swipeCalls.isEmpty)
    }

    func testParseAcceptsFalseAsNoExpectation() {
        XCTAssertEqual(try ActionExpectation.parse(["expect_change": .bool(false)]).get(), nil)
    }

    func testParseRefusesANonBoolean() {
        guard case .failure(let refusal) = ActionExpectation.parse(["expect_change": .string("yes")]) else {
            return XCTFail("a string is not a boolean")
        }
        XCTAssertEqual(refusal.message, "expect_change must be true or false")
    }

    func testParseRefusesATimeoutAlone() {
        guard case .failure(let refusal) = ActionExpectation.parse(["expect_timeout": .number(2)]) else {
            return XCTFail("a timeout needs something to wait for")
        }
        XCTAssertTrue(refusal.message.hasPrefix("expect_timeout applies only with"), refusal.message)
    }

    // MARK: - The wait itself

    func testTheWaitStopsAtTheDeadlineAfterOneLastRead() {
        var now: CFAbsoluteTime = 0
        var pauses: [useconds_t] = []
        let stub = StubDescriber()
        stub.describeResult = screen("Same")
        let outcome = ScreenChangeWait.run(
            from: screen("Same").elements, timeoutSeconds: 3, describer: stub, isCancelled: { false },
            clock: { now }, pause: { pauses.append($0); now += Double($0) / 1_000_000 })
        XCTAssertFalse(outcome.changed)
        XCTAssertEqual(pauses, [200_000, 400_000, 800_000, 1_600_000])
        XCTAssertEqual(stub.describeCallCount, 5)
    }

    func testACancelledWaitEndsUnchanged() {
        let stub = StubDescriber()
        stub.describeResult = screen("Other")
        let outcome = ScreenChangeWait.run(
            from: screen("Same").elements, timeoutSeconds: 5, describer: stub, isCancelled: { true })
        XCTAssertFalse(outcome.changed)
        XCTAssertTrue(outcome.text.contains("cancelled"), outcome.text)
    }
}
