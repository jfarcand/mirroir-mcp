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
// ABOUTME: Tests that serve's agent calls wait for the OCR warm-up off the serial loop, leaving it to other work.
// ABOUTME: Covers waiting, release, timeout, a departed client, which calls wait, and the status line.

import Foundation
import HelperLib
import os
import XCTest
@testable import mirroir_mcp

final class TextRecognitionWarmUpTests: XCTestCase {

    func testNoWarmUpMeansNoWait() {
        let warmUp = TextRecognitionWarmUp()
        XCTAssertTrue(warmUp.waitUntilFinished(timeout: 0))
        XCTAssertNil(warmUp.runningFor())
        XCTAssertNil(warmUp.statusLine())
    }

    func testAWaitingCallIsReleasedWhenTheWarmUpFinishes() {
        let warmUp = TextRecognitionWarmUp()
        warmUp.begin()
        let released = expectation(description: "released")
        Thread {
            XCTAssertTrue(warmUp.waitUntilFinished(timeout: 10))
            released.fulfill()
        }.start()
        Thread.sleep(forTimeInterval: 0.05)
        warmUp.finish()
        wait(for: [released], timeout: 5)
    }

    func testAWaitGivesUpAtItsTimeout() {
        let warmUp = TextRecognitionWarmUp()
        warmUp.begin()
        XCTAssertFalse(warmUp.waitUntilFinished(timeout: 0.05, checkEvery: 0.01))
    }

    func testAWaitEndsWhenItsClientLeaves() {
        let warmUp = TextRecognitionWarmUp()
        warmUp.begin()
        let started = Date()
        XCTAssertFalse(warmUp.waitUntilFinished(timeout: 10, checkEvery: 0.01, isCancelled: { true }))
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
    }

    func testOnlyToolCallsOtherThanStatusWait() {
        XCTAssertTrue(TextRecognitionWarmUp.callWaits(method: "tools/call", toolName: "describe_screen"))
        XCTAssertFalse(TextRecognitionWarmUp.callWaits(method: "tools/call", toolName: "status"))
        XCTAssertFalse(TextRecognitionWarmUp.callWaits(method: "tools/list", toolName: nil))
        XCTAssertFalse(TextRecognitionWarmUp.callWaits(method: "initialize", toolName: nil))
    }

    func testStatusSaysHowLongTheWarmUpHasRun() {
        let warmUp = TextRecognitionWarmUp()
        let start = Date(timeIntervalSince1970: 1_000)
        warmUp.begin(at: start)
        let line = warmUp.statusLine(at: start.addingTimeInterval(42))
        XCTAssertEqual(line?.hasPrefix("OCR warm-up running for 42 s"), true)
        warmUp.finish()
        XCTAssertNil(warmUp.statusLine())
    }

    func testTheStartupWarmUpIsTrackedUntilItsReadEnds() {
        let warmUp = TextRecognitionWarmUp()
        let gate = DispatchSemaphore(value: 0)
        let thread = MirroirMCP.warmUpTextRecognition(using: {
            gate.wait()
            return StubTextRecognizer()
        }, report: { _ in }, tracker: warmUp)
        XCTAssertNotNil(warmUp.runningFor(), "running from the moment the server starts it")
        gate.signal()
        XCTAssertTrue(warmUp.waitUntilFinished(timeout: 10))
        XCTAssertTrue(thread.isExecuting || thread.isFinished)
    }

    /// The point of the gate: while an agent call waits for the warm-up, the
    /// loop runs other work, which for serve is the viewer's input.
    func testAnAgentCallWaitsOffTheLoopWhileTheWarmUpRuns() {
        let policy = PermissionPolicy(skipPermissions: true, config: nil)
        let server = MCPServer(policy: policy, transport: .http)
        let calls = OSAllocatedUnfairLock(initialState: 0)
        server.registerTool(MCPToolDefinition(
            name: "probe", description: "Counts its calls.",
            inputSchema: ["type": .string("object"), "properties": .object([:])],
            handler: { _ in
                calls.withLock { $0 += 1 }
                return .text("ran")
            }))
        let loop = SerialJobLoop()
        Thread { loop.run() }.start()
        let warmUp = TextRecognitionWarmUp()
        warmUp.begin()
        let token = String(repeating: "k", count: ServeToken.minimumLength)
        let responder = ServeCommand.responder(
            for: server, endpoint: MCPHTTPEndpoint.Config(gate: AccessGate(credential: .serveToken(token)), allowedOrigins: []), on: loop,
            warmUp: warmUp)
        let request = HTTPRequest(
            method: "POST", path: "/mcp",
            headers: ["authorization": "Bearer " + token, "content-type": "application/json"],
            body: Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"probe","arguments":{}}}"#.utf8))

        let answered = expectation(description: "the agent call is answered")
        Thread {
            XCTAssertEqual(responder.respond(request, RecordingExchangeChannel()).whole?.status, 200)
            answered.fulfill()
        }.start()
        Thread.sleep(forTimeInterval: 0.1)

        XCTAssertEqual(loop.perform { "viewer input ran" }, "viewer input ran", "the loop is free")
        XCTAssertEqual(calls.withLock { $0 }, 0, "the agent call has not run during the warm-up")
        warmUp.finish()
        wait(for: [answered], timeout: 5)
        XCTAssertEqual(calls.withLock { $0 }, 1)
    }
}
