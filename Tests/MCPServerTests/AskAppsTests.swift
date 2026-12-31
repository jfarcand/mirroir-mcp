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
// ABOUTME: askApps from the tool call to the launch: who may cause the question, what each answer opens, and for how long.
// ABOUTME: A scripted owner stands in for the dialog, which needs a person at the Mac; the rest is the real server.

import CoreFoundation
import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class AskAppsTests: XCTestCase {

    /// Answers from a script and keeps what it was asked. The real dialog is checked by hand, on the Mac.
    private final class ScriptedOwner: AppApprovalAsking, @unchecked Sendable {
        var answers: [AppApprovalAnswer]
        var asked: [AppApprovalQuestion] = []
        var whileAsked: () -> Void = {}
        init(_ answers: [AppApprovalAnswer]) { self.answers = answers }
        func ask(_ question: AppApprovalQuestion, call: MCPCallControl) -> AppApprovalAnswer {
            asked.append(question)
            whileAsked()
            return answers.isEmpty ? .refused : answers.removeFirst()
        }
    }

    private var lockFile = ""
    private let clock = Clock()

    private final class Clock: @unchecked Sendable {
        // @unchecked Sendable: read and moved on the test's thread alone.
        var now = Date(timeIntervalSince1970: 0)
        var pauses: [TimeInterval] = []
    }

    override func setUp() {
        lockFile = NSTemporaryDirectory() + UUID().uuidString + "/asking.lock"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: (lockFile as NSString).deletingLastPathComponent)
    }

    /// A server with the real launch_app, run_steps and tap handlers over a stub phone.
    private func server(_ owner: ScriptedOwner, transport: MCPTransport = .stdio, input: StubInput = StubInput(),
                        config: PermissionConfig = PermissionConfig(allow: ["*"], askApps: ["Mail"])) -> MCPServer {
        let policy = PermissionPolicy(skipPermissions: false, config: config,
                                      ownerAllowed: { AppApprovals.allows($0) })
        let path = lockFile, clock = clock
        let server = MCPServer(policy: policy, transport: transport, approvals: AppApprovals(
            asking: owner, lockPath: { path }, now: { clock.now }, pause: { clock.pauses.append($0) }))
        let registry = makeTestRegistry(bridge: StubBridge(), input: input, capture: StubCapture(),
                                        recorder: StubRecorder(), describer: StubDescriber())
        MirroirMCP.registerNavigationTools(server: server, registry: registry, policy: policy)
        MirroirMCP.registerRunStepsTools(server: server, registry: registry, policy: policy)
        _ = server.handleRequest(JSONRPCRequest(jsonrpc: "2.0", id: .number(0), method: "initialize", params: .object([
            "protocolVersion": .string("2025-11-25"), "capabilities": .object([:]),
            "clientInfo": .object(["name": .string("claude-code"), "version": .string("1")]),
        ])))
        return server
    }

    /// The tool's error text, or nil when it did not fail.
    @discardableResult
    private func call(_ server: MCPServer, _ tool: String, _ arguments: [String: JSONValue],
                      _ control: MCPCallControl = MCPCallControl()) -> String? {
        let response = server.handleRequest(JSONRPCRequest(
            jsonrpc: "2.0", id: .number(1), method: "tools/call",
            params: .object(["name": .string(tool), "arguments": .object(arguments)])), call: control)
        guard response?.result?.member("isError")?.asBool() == true,
              case .array(let content)? = response?.result?.member("content") else { return nil }
        return content.first?.member("text")?.asString()
    }

    private func launch(_ server: MCPServer, _ app: String, _ control: MCPCallControl = MCPCallControl()) -> String? {
        call(server, "launch_app", ["name": .string(app)], control)
    }

    /// Over HTTP only a call `mirroir connect` passed on may cause the question, and its yes is its session's alone.
    func testAnAppConnectedOnThisMacIsAskedForAndAnotherSessionAsksAgain() {
        let owner = ScriptedOwner([.session, .refused])
        let server = server(owner, transport: .http)
        func from(_ session: String) -> MCPCallControl { MCPCallControl(localClient: LocalClient(name: "Claude", session: session)) }
        XCTAssertNotNil(launch(server, "Mail"))
        XCTAssertNotNil(launch(server, "Mail", MCPCallControl(caller: "g1", callerRules: { .everything },
                                                             localClient: LocalClient(name: "Claude", session: "a"))))
        XCTAssertEqual(owner.asked.count, 0)
        XCTAssertNil(launch(server, "Mail", from("a")))
        XCTAssertNil(launch(server, "Mail", from("a")))
        XCTAssertEqual(owner.asked.map(\.client), ["Claude"])
        XCTAssertNotNil(launch(server, "Mail", from("b")))
        XCTAssertEqual(owner.asked.count, 2)
    }

    func testAllowOnceOpensForThatCallAlone() {
        let input = StubInput()
        let owner = ScriptedOwner([.once, .refused])
        let server = server(owner, input: input)
        XCTAssertFalse(launch(server, "mail")?.contains("askApps") == true)
        XCTAssertEqual(input.launchAppCalls, ["mail"])
        XCTAssertEqual(owner.asked, [AppApprovalQuestion(app: "Mail", client: "claude-code", seconds: 60)],
                       "the owner's spelling is shown, not the agent's")
        XCTAssertTrue(launch(server, "Mail")?.contains("Don't Allow") == true)
        XCTAssertEqual(owner.asked.count, 2)
        XCTAssertEqual(input.launchAppCalls.count, 1)
    }

    func testAllowForTheSessionAsksOnce() {
        let input = StubInput()
        let owner = ScriptedOwner([.session])
        let server = server(owner, input: input)
        _ = launch(server, "Mail")
        _ = launch(server, "Mail")
        XCTAssertEqual(owner.asked.count, 1)
        XCTAssertEqual(input.launchAppCalls.count, 2)
    }

    func testEveryEndingWithoutAllowKeepsTheAppClosed() {
        for answer in [AppApprovalAnswer.refused, .unanswered, .notShown("no screen")] {
            let input = StubInput()
            XCTAssertNotNil(launch(server(ScriptedOwner([answer]), input: input), "Mail"), "\(answer)")
            XCTAssertEqual(input.launchAppCalls, [], "\(answer)")
        }
    }

    func testDontAllowIsRememberedForAWhile() {
        let owner = ScriptedOwner([.refused, .once])
        let server = server(owner)
        _ = launch(server, "Mail")
        clock.now += AppApprovals.refusalSeconds - 1
        XCTAssertTrue(launch(server, "Mail")?.contains("Don't Allow") == true)
        XCTAssertEqual(owner.asked.count, 1)
        clock.now += 2
        _ = launch(server, "Mail")
        XCTAssertEqual(owner.asked.count, 2)
    }

    func testNoQuestionWhenAnotherRuleRefusesAnyway() {
        let owner = ScriptedOwner([.once, .once, .once])
        let blocked = server(owner, config: PermissionConfig(allow: ["*"], blockedApps: ["Mail"], askApps: ["Mail"]))
        XCTAssertTrue(launch(blocked, "Mail")?.contains("blockedApps") == true, "blockedApps wins")
        let driving = server(owner, config: PermissionConfig(
            allow: ["*"], askApps: ["Mail"], driving: DrivingRules(on: true, allowedApps: ["Maps"])))
        XCTAssertNotNil(launch(driving, "Mail"))
        let steps = server(owner)
        let bad: [[JSONValue]] = [
            [.string("launch: Mail"), .string("no such step: x")],
            [.string("launch: Mail"), .string("reset_app: Mail")],
        ]
        for list in bad { XCTAssertNotNil(call(steps, "run_steps", ["steps": .array(list)])) }
        XCTAssertEqual(owner.asked, [])
    }

    func testRunStepsAsksBeforeTheFirstStep() {
        let owner = ScriptedOwner([.refused])
        let input = StubInput()
        let text = call(server(owner, input: input), "run_steps", ["steps": .array([
            .string("home"), .string("condition: visible \"X\" -> launch: Mail")])])
        XCTAssertTrue(text?.contains("Nothing was run") == true, text ?? "nil")
        XCTAssertEqual(owner.asked.count, 1)
        XCTAssertEqual(input.launchAppCalls, [])
    }

    func testTwoUnansweredQuestionsStopTheQuestionsForAWhile() {
        let owner = ScriptedOwner([.unanswered, .unanswered, .unanswered, .refused])
        let server = server(owner, config: PermissionConfig(allow: ["*"], askApps: ["Mail", "Books"]))
        _ = launch(server, "Mail")
        _ = launch(server, "Books")
        XCTAssertTrue(launch(server, "Mail")?.contains("went unanswered") == true)
        XCTAssertEqual(owner.asked.count, 2, "an agent that nobody answers may not keep a question open")
        clock.now += AppApprovals.refusalSeconds
        _ = launch(server, "Mail")
        _ = launch(server, "Mail")
        XCTAssertEqual(owner.asked.count, 4, "the count starts again after the wait")
    }

    func testAnAnswerOrAWithdrawnQuestionIsNoSilence() {
        let owner = ScriptedOwner([.unanswered, .once, .unanswered, .unanswered, .once])
        let server = server(owner)
        for _ in 1 ... 3 { _ = launch(server, "Mail") }
        let cancelled = MCPCallControl()
        owner.whileAsked = { cancelled.cancel(reason: "stopped") }
        _ = launch(server, "Mail", cancelled)
        owner.whileAsked = {}
        _ = launch(server, "Mail")
        XCTAssertEqual(owner.asked.count, 5)
    }

    /// The second click of a double click must not answer the next question.
    func testTwoQuestionsNeverFollowEachOtherAtOnce() {
        let owner = ScriptedOwner([.once, .once, .once])
        let server = server(owner, config: PermissionConfig(allow: ["*"], askApps: ["Mail", "Books"]))
        _ = call(server, "run_steps", ["steps": .array([.string("launch: Mail"), .string("launch: Books")])])
        XCTAssertEqual(owner.asked.map(\.app), ["Mail", "Books"])
        XCTAssertEqual(clock.pauses, [AppApprovals.secondsBetweenQuestions])
        clock.now += AppApprovals.secondsBetweenQuestions
        _ = launch(server, "Mail")
        XCTAssertEqual(clock.pauses.count, 1)
    }

    func testOnlyAnAgentOnThisMacMayAsk() {
        let owner = ScriptedOwner([.once, .once])
        XCTAssertTrue(launch(server(owner, transport: .http), "Mail")?.contains("running on that Mac") == true)
        XCTAssertNotNil(launch(server(owner), "Mail", MCPCallControl(caller: "grant")))
        XCTAssertEqual(owner.asked, [])
    }

    func testInputIsHeldWhileTheQuestionIsOpen() {
        let owner = ScriptedOwner([.once])
        let path = lockFile
        owner.whileAsked = {
            XCTAssertTrue(OpenQuestion.isOpen(at: path))
            XCTAssertNil(OpenQuestion.open(at: path), "one question at a time")
            XCTAssertNotNil(InputHold.refusal(tools: ["tap"], pause: nil, asking: OpenQuestion.isOpen(at: path)))
            XCTAssertNil(InputHold.refusal(tools: ["describe_screen"], pause: nil, asking: true))
            XCTAssertNil(InputHold.refusal(tools: ["touch"], arguments: ["action": .string("end")],
                                           pause: nil, asking: true), "a held finger is always lifted")
            let held = PausableInput(wrapping: StubInput(), state: { nil }, asking: { true })
            XCTAssertNotNil(held.tap(x: 1, y: 1, cursorMode: nil))
        }
        _ = launch(server(owner), "Mail")
        XCTAssertEqual(owner.asked.count, 1)
        XCTAssertFalse(OpenQuestion.isOpen(at: path))
        XCTAssertNil(InputHold.refusal(tools: ["tap"], pause: nil, asking: OpenQuestion.isOpen(at: path)))
    }

    func testAnAppToAskAboutIsClosedToEveryOtherWay() {
        let policy = PermissionPolicy(skipPermissions: true, config: PermissionConfig(askApps: ["Mail"]))
        XCTAssertTrue(policy.restrictsApps)
        XCTAssertNotEqual(policy.checkAppLaunch("Mail"), .allowed)
        XCTAssertNotEqual(policy.checkURLOpen("message://x"), .allowed)
        XCTAssertEqual(policy.checkAppLaunch("Maps"), .allowed)
        let icon = TapPoint(text: "Mail", tapX: 100, tapY: 200, confidence: 1)
        let pill = TapPoint(text: "Q Rechercher", tapX: 172, tapY: 625, confidence: 1)
        XCTAssertNotNil(BlockedAppTapGuard.refusal(
            at: CGPoint(x: 100, y: 170), elements: [icon, pill], windowHeight: 762, policy: policy))
    }

    func testOnlyTheAllowButtonsAllow() {
        XCTAssertEqual(MacApprovalDialog.answer(CFOptionFlags(kCFUserNotificationDefaultResponse)), .refused)
        XCTAssertEqual(MacApprovalDialog.answer(CFOptionFlags(kCFUserNotificationAlternateResponse)), .once)
        XCTAssertEqual(MacApprovalDialog.answer(CFOptionFlags(kCFUserNotificationOtherResponse)), .session)
        XCTAssertEqual(MacApprovalDialog.answer(CFOptionFlags(kCFUserNotificationCancelResponse)), .unanswered)
    }

    func testTheClientsNameCannotDisguiseTheQuestion() {
        XCTAssertEqual(LocalAsker.shownName("a\nb\u{202E}c"), "a b c")
        XCTAssertEqual(LocalAsker.shownName(String(repeating: "x", count: 99))?.count, LocalAsker.longestName)
        XCTAssertNil(LocalAsker.shownName(" \n"))
        let unnamed = AppApprovalQuestion(app: "Mail", client: nil, seconds: 60)
        XCTAssertEqual(MacApprovalDialog.title(unnamed), "An agent on this Mac wants to open Mail on your iPhone.")
    }
}
