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
// ABOUTME: Tests for RelayAgentHealth: check_health's lines, built by the real formatters, read into checks and a phone
// ABOUTME: row, and the loopback call that carries the serve token and a capped timeout.

import XCTest
@testable import mirroir_mcp

final class RelayAgentHealthTests: XCTestCase {

    /// The agent's HTTP endpoint, played by a closure. A double: a real agent needs the Mac's
    /// grants and a phone, which the tests do not have.
    private final class AgentTransport: RemoteTransport, @unchecked Sendable {
        // @unchecked Sendable: `log` is guarded by `lock`.
        private let lock = NSLock()
        private var log: [(RemoteRequest, Double)] = []
        let reply: Result<RemoteReply, RemoteTargetError>

        init(_ reply: Result<RemoteReply, RemoteTargetError>) { self.reply = reply }

        var requests: [(RemoteRequest, Double)] { lock.withLock { log } }

        func send(_ request: RemoteRequest, timeoutSeconds: Double) -> Result<RemoteReply, RemoteTargetError> {
            lock.withLock { log.append((request, timeoutSeconds)) }
            return reply
        }
    }

    private let report = [
        "Issues detected", "",
        "[ok] 'iPhone Mirroring' process is running",
        "[ok] 'iPhone Mirroring' connected (window: 318x701)",
        CaptureHealthLine.line(captureMs: 40, captured: true, miss: nil, screenRecordingGranted: true, grantee: nil),
        "[ok] Text recognition working (120 ms)",
        InputGrantCheck.healthLine(DoctorCheck(name: "Accessibility", status: .failed, detail: "not allowed",
                                               fixHint: "turn it on")),
        "[WARN] mirroir-mcp 0.57.0 is available",
    ].joined(separator: "\n")

    func testEveryMarkedLineIsACheck() {
        let read = RelayAgentHealth.report(text: report)
        XCTAssertTrue(read.answered)
        XCTAssertEqual(read.checks.map(\.name), ["iPhone Mirroring", "iPhone", "Screen Recording", "Text recognition",
                                                 "Accessibility", "Agent"])
        XCTAssertEqual(read.checks.map(\.status), [.ok, .ok, .ok, .ok, .fail, .info])
        XCTAssertEqual(read.checks[4].detail, "Accessibility: not allowed — turn it on")
        XCTAssertEqual(read.checks[4].fixURL, PermissionGuidance.Pane.accessibility.url)
        XCTAssertNil(read.checks[2].fixURL, "a granted pane has nothing to fix")
    }

    private func phone(_ state: WindowState, _ block: SessionBlock? = nil) -> RelayConsoleSnapshot.Row {
        RelayAgentHealth.phone(status: MirroringStateReading(state: state, info: nil, block: block)
            .statusLine(name: "iphone") + "\n\nA newer version is available")
    }

    func testThePhoneRowSaysInAFewWordsWhyItIsNotUsable() {
        func away(_ note: String) -> RelayConsoleSnapshot.Row {
            .init(status: .info, detail: RelayConsoleText.phoneNotConnected, note: note)
        }
        XCTAssertEqual(phone(.connected), .init(status: .ok, detail: RelayConsoleText.phoneConnected))
        XCTAssertEqual(phone(.connected, SessionBlock(quoted: [], move: .showMirroring)),
                       away(MirroringStateReading.hiddenNote))
        XCTAssertEqual(phone(.paused, SessionBlock(quoted: ["Timed Out", "iPhone Mirroring timed out connecting.",
                                                            "[Try Again]"], move: .pressConnect)),
                       away("Timed Out"))
        XCTAssertEqual(phone(.notRunning), away("'iphone' is not open."))
        XCTAssertEqual(phone(.noWindow), away("app is running but no mirroring window found"))
    }

    func testThePhoneProbeCallsStatusWithAShortTimeout() throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 1, "result": ["content": [["type": "text", "text": "Connected — mirroring active"]]],
        ])
        let transport = AgentTransport(.success(RemoteReply(status: 200, body: body)))
        XCTAssertEqual(RelayAgentHealth.phone(port: 8765, token: "serve-token", transport: transport).status, .ok)
        let (request, timeout) = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(timeout, RelayAgentHealth.statusTimeoutSeconds)
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.body)) as? [String: Any])
        XCTAssertEqual((sent["params"] as? [String: Any])?["name"] as? String, "status")

        let silent = AgentTransport(.failure(.call("connection refused")))
        XCTAssertEqual(RelayAgentHealth.phone(port: 8765, token: "serve-token", transport: silent),
                       .init(status: .wait, detail: RelayConsoleText.agentNotAnswering))
    }

    func testOnlyAMissingGrantHoldsTheStartStep() {
        XCTAssertTrue(RelayAgentHealth.grantMissing(in: RelayAgentHealth.report(text: report)))
        XCTAssertFalse(RelayAgentHealth.grantMissing(in: RelayAgentHealth.report(
            text: "[ok] Accessibility: allowed\n[FAIL] 'iPhone Mirroring' is not running: open it")))
        XCTAssertFalse(RelayAgentHealth.grantMissing(in: RelayAgentHealth.report(text: "[WARN] Screen Recording slow")))
        func capture(granted: Bool, _ miss: CaptureMiss) -> RelayAgentHealth.Report {
            RelayAgentHealth.report(text: CaptureHealthLine.line(
                captureMs: 0, captured: false, miss: miss, screenRecordingGranted: granted, grantee: nil))
        }
        XCTAssertTrue(RelayAgentHealth.grantMissing(in: capture(granted: false, .noWindow)))
        for miss in [CaptureMiss.noWindow, .displayAsleep(.captureError)] {
            let report = capture(granted: true, miss)
            XCTAssertFalse(RelayAgentHealth.grantMissing(in: report), "\(miss)")
            XCTAssertNil(report.checks.first?.fixURL)
            XCTAssertNil(MenuBarSystem.missingGrant(in: report))
        }
    }

    func testTheProbeCallsCheckHealthOnLoopbackWithTheTokenAndACappedTimeout() throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 1, "result": ["content": [["type": "text", "text": report]]],
        ])
        let transport = AgentTransport(.success(RemoteReply(status: 200, body: body)))
        let read = RelayAgentHealth.probe(port: 8765, token: "serve-token", transport: transport)

        XCTAssertEqual(read.checks.count, 6)
        let (request, timeout) = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.url.absoluteString, "http://127.0.0.1:8765/mcp")
        XCTAssertEqual(request.headers["Authorization"], "Bearer serve-token")
        XCTAssertEqual(timeout, RelayAgentHealth.callTimeoutSeconds)
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.body)) as? [String: Any])
        XCTAssertEqual((sent["params"] as? [String: Any])?["name"] as? String, "check_health")
    }

    func testAnAgentThatDoesNotAnswerIsWaitedFor() {
        let transport = AgentTransport(.failure(.call("connection refused")))
        let read = RelayAgentHealth.probe(port: 8765, token: "serve-token", transport: transport)
        XCTAssertFalse(read.answered)
        XCTAssertEqual(read.checks, [])
    }
}
