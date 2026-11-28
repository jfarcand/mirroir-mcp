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
// ABOUTME: Tests for read_clipboard: the copy keys, what counts as the phone's text, the failures and the tool.
// ABOUTME: A scripted pasteboard stands in for the Mac's, so the developer's own clipboard is never touched.

import XCTest
import HelperLib
@testable import mirroir_mcp

/// The Mac pasteboard as a script: each look at the change count returns the
/// next count in `counts` (the last one repeats), and each look at what
/// arrived returns the next arrival.
final class ScriptedPasteboard: PasteboardAccessing, @unchecked Sendable {
    var counts: [Int]
    var arrivals: [PasteboardArrival]
    private(set) var countReads = 0
    private var arrivalReads = 0

    init(counts: [Int], arrivals: [PasteboardArrival] = []) {
        self.counts = counts
        self.arrivals = arrivals
    }

    func string() -> String? { nil }
    func replaceContents(with text: String) -> Bool { false }

    var changeCount: Int {
        defer { countReads += 1 }
        return counts[min(countReads, counts.count - 1)]
    }

    func arrival() -> PasteboardArrival {
        defer { arrivalReads += 1 }
        return arrivals[min(arrivalReads, arrivals.count - 1)]
    }
}

final class ClipboardReadTests: XCTestCase {

    private var input: StubInput!

    override func setUp() {
        super.setUp()
        input = StubInput()
    }

    override func tearDown() {
        _ = try? OwnerPause.resume()
        super.tearDown()
    }

    /// Read with a clock that moves one second per look, so a timeout ends at once.
    private func read(_ pasteboard: ScriptedPasteboard, selectAll: Bool = false, timeout: Int = 3,
                      cancelled: Bool = false) -> Result<String, ClipboardReader.Failure> {
        var now: CFAbsoluteTime = 0
        return ClipboardReader.read(
            selectAll: selectAll, timeoutSeconds: timeout, input: input, pasteboard: pasteboard,
            isCancelled: { cancelled },
            clock: { defer { now += 1 }; return now }, pause: { _ in })
    }

    private func failure(_ result: Result<String, ClipboardReader.Failure>) -> String {
        if case .failure(let failure) = result { return failure.message }
        XCTFail("expected a failure, got \(result)")
        return ""
    }

    // MARK: - The reader

    func testThePhonesTextIsReturnedAfterCmdC() {
        let pasteboard = ScriptedPasteboard(counts: [7, 7, 8], arrivals: [.remoteText("café crème")])
        XCTAssertEqual(try read(pasteboard).get(), "café crème")
        XCTAssertEqual(input.keyboardLog, ["key:command+c"])
    }

    func testSelectAllPressesCmdAFirst() {
        let pasteboard = ScriptedPasteboard(counts: [7, 8], arrivals: [.remoteText("x")])
        XCTAssertEqual(try read(pasteboard, selectAll: true).get(), "x")
        XCTAssertEqual(input.keyboardLog, ["key:command+a", "key:command+c"])
    }

    func testNothingArrivingFailsAndNeverReturnsTheMacsClipboard() {
        let pasteboard = ScriptedPasteboard(counts: [7], arrivals: [.remoteText("old value")])
        let message = failure(read(pasteboard))
        XCTAssertTrue(message.contains("Nothing arrived from the phone within 3s"), message)
        XCTAssertTrue(message.contains("Handoff"), message)
        XCTAssertFalse(message.contains("old value"))
    }

    func testACopyMadeOnTheMacIsPassedOver() {
        let pasteboard = ScriptedPasteboard(counts: [7, 8, 8, 9], arrivals: [.local, .remoteText("phone")])
        XCTAssertEqual(try read(pasteboard, timeout: 10).get(), "phone")
    }

    func testOnlyACopyMadeOnTheMacFailsAndSaysSo() {
        let pasteboard = ScriptedPasteboard(counts: [7, 8], arrivals: [.local])
        let message = failure(read(pasteboard))
        XCTAssertTrue(message.contains("from a copy made on this Mac, not the phone"), message)
    }

    func testACopyWithNoTextFails() {
        let pasteboard = ScriptedPasteboard(counts: [7, 8], arrivals: [.remoteWithoutText])
        XCTAssertTrue(failure(read(pasteboard)).contains("with no text in it"))
    }

    func testAKeyThatWasNotSentStopsTheRead() {
        input.pressKeyResultByKey["a"] = TypeResult(success: false, error: "window not found")
        let pasteboard = ScriptedPasteboard(counts: [7, 8], arrivals: [.remoteText("x")])
        let message = failure(read(pasteboard, selectAll: true))
        XCTAssertEqual(message, "Command-A was not sent: window not found")
        XCTAssertEqual(input.keyboardLog, ["key:command+a"], "no Cmd+C after a failed Cmd+A")
    }

    func testACancelledCallStopsTheWait() {
        let pasteboard = ScriptedPasteboard(counts: [7, 8], arrivals: [.remoteText("x")])
        XCTAssertTrue(failure(read(pasteboard, cancelled: true)).contains("cancelled"))
    }

    // MARK: - The tool

    private func server(_ pasteboard: ScriptedPasteboard) -> MCPServer {
        let policy = PermissionPolicy(skipPermissions: true, config: nil)
        let server = MCPServer(policy: policy, transport: .stdio)
        MirroirMCP.registerClipboardTools(
            server: server, registry: makeTestRegistry(bridge: StubBridge(), input: input),
            pasteboard: pasteboard)
        return server
    }

    private func call(_ server: MCPServer, _ args: [String: JSONValue]) -> (text: String, isError: Bool) {
        let request = JSONRPCRequest(
            jsonrpc: "2.0", id: .number(1), method: "tools/call",
            params: .object(["name": .string("read_clipboard"), "arguments": .object(args)]))
        guard let response = server.handleRequest(request),
              case .object(let result) = response.result,
              case .array(let content) = result["content"],
              case .object(let first) = content.first,
              case .string(let text) = first["text"] else { return ("", false) }
        if case .bool(let isError) = result["isError"] { return (text, isError) }
        return (text, false)
    }

    func testTheToolReturnsThePhonesText() {
        let reply = call(server(ScriptedPasteboard(counts: [1, 2], arrivals: [.remoteText("ABC-123")])),
                         ["select_all": .bool(true)])
        XCTAssertFalse(reply.isError, reply.text)
        XCTAssertEqual(reply.text, "The phone's clipboard (7 characters):\nABC-123")
        XCTAssertEqual(input.keyboardLog, ["key:command+a", "key:command+c"])
    }

    func testBadArgumentsAreRefusedBeforeAnyKey() {
        let server = server(ScriptedPasteboard(counts: [1, 2], arrivals: [.remoteText("x")]))
        XCTAssertTrue(call(server, ["select_all": .string("yes")]).text.contains("select_all must be true or false"))
        XCTAssertTrue(call(server, ["timeout": .number(0)]).text.contains("timeout must be"))
        XCTAssertTrue(input.keyboardLog.isEmpty)
    }

    func testThePauseRefusesTheTool() throws {
        let server = server(ScriptedPasteboard(counts: [1, 2], arrivals: [.remoteText("x")]))
        _ = try OwnerPause.pause(reason: nil)
        let reply = call(server, [:])
        XCTAssertTrue(reply.isError)
        XCTAssertTrue(reply.text.contains("owner paused"), reply.text)
        XCTAssertTrue(input.keyboardLog.isEmpty)
    }

    func testTheToolNeedsPermissionAndIsUnsupportedOnAMacWindow() {
        XCTAssertTrue(PermissionPolicy.mutatingTools.contains("read_clipboard"))
        XCTAssertNotNil(MacOSAppTarget.profile.refusal(of: .readClipboard, targetName: "notes", supportedOn: []))
    }
}
