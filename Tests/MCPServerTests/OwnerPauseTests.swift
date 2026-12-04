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
// ABOUTME: Tests for the owner's pause: the pause file, the pause/resume commands, and the refusals it causes.
// ABOUTME: Server tests write the real pause file in the throwaway test home and remove it in tearDown.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class OwnerPauseTests: XCTestCase {

    private var scratch: String!

    override func setUp() {
        super.setUp()
        scratch = NSTemporaryDirectory() + "owner-pause-\(UUID().uuidString)"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: scratch)
        try? FileManager.default.removeItem(atPath: OwnerPause.path)
        super.tearDown()
    }

    private var scratchFile: String { scratch + "/" + OwnerPause.fileName }

    // MARK: - The pause file

    func testPauseThenResume() throws {
        XCTAssertNil(OwnerPause.current(at: scratchFile))
        let state = try OwnerPause.pause(reason: "dinner", at: scratchFile,
                                         now: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(state.since, "1970-01-01T00:00:00Z")
        XCTAssertEqual(OwnerPause.current(at: scratchFile), state)
        XCTAssertTrue(try OwnerPause.resume(at: scratchFile))
        XCTAssertNil(OwnerPause.current(at: scratchFile))
        XCTAssertFalse(try OwnerPause.resume(at: scratchFile), "nothing left to resume")
    }

    func testADamagedPauseFileStillPauses() throws {
        try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: URL(fileURLWithPath: scratchFile))
        XCTAssertNotNil(OwnerPause.current(at: scratchFile))
    }

    func testThePauseStopsInputAndNothingElse() {
        let state = OwnerPause.State(since: "now", reason: "on a call")
        for tool in ["tap", "type_text", "run_steps", "generate_skill", "launch_app", "set_network"] {
            XCTAssertNotNil(OwnerPause.refusal(tool: tool, state: state), tool)
        }
        for tool in ["describe_screen", "screenshot", "status", "save_note", "switch_target"] {
            XCTAssertNil(OwnerPause.refusal(tool: tool, state: state), tool)
        }
        XCTAssertNil(OwnerPause.refusal(tool: "tap", state: nil))
        let text = OwnerPause.refusal(tool: "tap", state: state) ?? ""
        XCTAssertTrue(text.contains("(\"on a call\")"), text)
        XCTAssertTrue(text.contains("mirroir-mcp resume"), text)
        XCTAssertTrue(text.hasSuffix(AgentInstruction.ownerResumes), "the agent is told never to lift it: \(text)")
        XCTAssertFalse(text.contains("permissions"), "a pause is not a permission: \(text)")
    }

    func testLiftingAHeldFingerIsNeverRefused() {
        let state = OwnerPause.State(since: "now", reason: nil)
        XCTAssertNil(OwnerPause.refusal(tool: "touch", arguments: ["action": .string("end")], state: state))
        XCTAssertNil(OwnerPause.refusal(tool: "touch", arguments: ["action": .string("cancel")], state: state))
        XCTAssertNotNil(OwnerPause.refusal(tool: "touch", arguments: ["action": .string("begin")], state: state))
    }

    // MARK: - The input decorator

    func testTheDecoratorRefusesInputWhilePausedAndForwardsOtherwise() {
        let inner = StubInput()
        let paused = PausableInput(wrapping: inner, state: { OwnerPause.State(since: "now", reason: nil) })
        XCTAssertNotNil(paused.tap(x: 1, y: 1, cursorMode: nil))
        XCTAssertFalse(paused.typeText("never").success)
        XCTAssertNotNil(paused.swipe(fromX: 1, fromY: 1, toX: 2, toY: 2, durationMs: 100, cursorMode: nil))
        XCTAssertNotNil(paused.launchApp(name: "Notes"))
        if case .success = paused.touch(.begin(x: 1, y: 1)) { XCTFail("a new touch waits for the owner") }
        _ = paused.touch(.cancel)
        XCTAssertTrue(inner.tapCalls.isEmpty)
        XCTAssertTrue(inner.typeCalls.isEmpty)
        XCTAssertTrue(inner.swipeCalls.isEmpty)

        let running = PausableInput(wrapping: inner, state: { nil })
        XCTAssertNil(running.tap(x: 1, y: 1, cursorMode: nil))
        XCTAssertEqual(inner.tapCalls.count, 1)
    }

    // MARK: - The commands

    func testPauseArguments() throws {
        XCTAssertNil(try PauseCommand.parsePause([]))
        XCTAssertEqual(try PauseCommand.parsePause(["--reason", " dinner "]), "dinner")
        XCTAssertThrowsError(try PauseCommand.parsePause(["--reason"]))
        XCTAssertThrowsError(try PauseCommand.parsePause(["--reason", "  "]))
        XCTAssertThrowsError(try PauseCommand.parsePause(["--why", "x"]))
        XCTAssertThrowsError(try PauseCommand.parsePause(["--reason", "x", "extra"]))
        XCTAssertThrowsError(try PauseCommand.validateResume(["now"]))
    }

    func testTheCommandsWriteAndRemoveTheFile() {
        XCTAssertEqual(PauseCommand.runPause(arguments: ["--reason", "dinner"], path: scratchFile), 0)
        XCTAssertEqual(OwnerPause.current(at: scratchFile)?.reason, "dinner")
        XCTAssertEqual(PauseCommand.runResume(arguments: [], path: scratchFile), 0)
        XCTAssertNil(OwnerPause.current(at: scratchFile))
        XCTAssertEqual(PauseCommand.runPause(arguments: ["--bad"], path: scratchFile), CLIDispatch.usageExitCode)
        XCTAssertNil(OwnerPause.current(at: scratchFile), "a refused command line writes nothing")
    }

    func testTheCommandsAreRouted() {
        guard case .subcommand(let pause, _) = CLIDispatch.route(["pause"]),
              case .subcommand(let resume, _) = CLIDispatch.route(["resume"]) else {
            return XCTFail("pause and resume are subcommands")
        }
        XCTAssertEqual(pause.name, PauseCommand.pauseName)
        XCTAssertEqual(resume.name, PauseCommand.resumeName)
    }

    // MARK: - The server and run_steps

    private func server(input: StubInput, describer: StubDescriber) -> MCPServer {
        let policy = PermissionPolicy(skipPermissions: true, config: nil)
        let server = MCPServer(policy: policy, transport: .stdio)
        let registry = makeTestRegistry(bridge: StubBridge(), input: input, describer: describer)
        MirroirMCP.registerTapTools(server: server, registry: registry, policy: policy)
        MirroirMCP.registerInfoTools(server: server, registry: registry, updateNotice: { nil },
                                     inputGrants: { [] },
                                     makeTextRecognizer: StubTextRecognizer.readingTheProbe)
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

    func testAPausedServerRefusesATapEvenWithPermissionsSkipped() throws {
        let input = StubInput()
        let server = server(input: input, describer: StubDescriber())
        _ = try OwnerPause.pause(reason: "dinner")
        let reply = call(server, "tap", ["x": .number(10), "y": .number(10)])
        XCTAssertTrue(reply.isError)
        XCTAssertTrue(reply.text.contains("owner paused"), reply.text)
        XCTAssertTrue(input.tapCalls.isEmpty)
        let status = call(server, "status", [:])
        XCTAssertFalse(status.isError, "reads still work while paused")
        XCTAssertTrue(status.text.contains("Paused by the owner since"), status.text)
        XCTAssertTrue(try OwnerPause.resume())
        XCTAssertFalse(call(server, "tap", ["x": .number(10), "y": .number(10)]).isError)
        XCTAssertEqual(input.tapCalls.count, 1)
    }

    /// read_clipboard presses Cmd+C on the phone, so a pause stops it, and the
    /// viewer's clipboard, which is judged as those two calls, stops with it.
    func testThePausedServerStopsTheViewersClipboardBothWays() throws {
        let server = server(input: StubInput(), describer: StubDescriber())
        XCTAssertTrue(server.permits(ViewerInputBridge.pasteTool))
        _ = try OwnerPause.pause(reason: nil)
        XCTAssertFalse(server.permits(ViewerInputBridge.pasteTool))
        XCTAssertFalse(server.permits(ViewerHub.copyTool))
        XCTAssertTrue(try OwnerPause.resume())
        XCTAssertTrue(server.permits(ViewerInputBridge.pasteTool))
        XCTAssertTrue(server.permits(ViewerHub.copyTool))
    }

    func testAPauseStopsAStepRun() throws {
        let input = StubInput()
        let describer = StubDescriber()
        describer.describeResult = ScreenDescriber.DescribeResult(
            elements: [TapPoint(text: "Search", tapX: 200, tapY: 840, confidence: 0.99)], screenshotBase64: "")
        let registry = makeTestRegistry(bridge: StubBridge(), input: input, describer: describer)
        guard let ctx = registry.resolveForTool([:]).context else { return XCTFail("no target") }
        _ = try OwnerPause.pause(reason: nil)
        let report = InlineStepRunner.run(
            [.tap(label: "Search"), .type(text: "never")],
            executor: InlineStepRunner.executor(for: ctx, registry: registry),
            policy: PermissionPolicy(skipPermissions: true, config: nil))
        XCTAssertTrue(report.failed)
        XCTAssertEqual(report.results.map(\.status), [.failed, .skipped])
        XCTAssertTrue(input.tapCalls.isEmpty)
        XCTAssertTrue(input.typeCalls.isEmpty)
    }
}
