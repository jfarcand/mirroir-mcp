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
// ABOUTME: Tests of `connect`: MCP over pipes, passed to a real HTTP endpoint on loopback and back.
// ABOUTME: Covers progress events, a cancel, an agent that starts late or never, and the headers of the stateless revision.

import Foundation
import HelperLib
import os
import XCTest
@testable import mirroir_mcp

final class AgentBridgeTests: XCTestCase {

    private static let token = String(repeating: "a", count: 64)
    private var servers: [NetworkHTTPServer] = []

    override func tearDown() {
        servers.forEach { $0.stop() }
        servers = []
    }

    /// The real endpoint, whose calls `dispatch` answers.
    private func serve(port: UInt16 = 0,
                       _ dispatch: @escaping @Sendable (JSONRPCRequest, MCPCallControl) -> JSONRPCResponse?) throws -> UInt16 {
        let server = NetworkHTTPServer(mode: .loopback(port: port)) { _ in }
        servers.append(server)
        let config = MCPHTTPEndpoint.Config(gate: AccessGate(credential: .serveToken(Self.token)), allowedOrigins: [])
        try server.start(responder: HTTPResponder(
            refuse: { MCPHTTPEndpoint.refusalBeforeBody($0, config: config, report: $1) },
            respond: { MCPHTTPEndpoint.respond(to: $0, config: config, channel: $1, dispatch: dispatch) }))
        return try XCTUnwrap(server.boundPort)
    }

    private func bridge(port: UInt16, token: String = AgentBridgeTests.token, startWait: TimeInterval = 0) -> AgentBridge {
        AgentBridge(startWait: startWait) { .init(port: port, token: token) }
    }

    /// What `bridge` writes for `lines`, one JSON object a line.
    private func talk(_ lines: [String], through bridge: AgentBridge) throws -> [[String: Any]] {
        let input = Pipe()
        let output = Pipe()
        input.fileHandleForWriting.write(Data((lines.joined(separator: "\n") + "\n").utf8))
        try input.fileHandleForWriting.close()
        bridge.run(input: input.fileHandleForReading, output: output.fileHandleForWriting)
        try output.fileHandleForWriting.close()
        return try output.fileHandleForReading.readDataToEndOfFile().split(separator: UInt8(ascii: "\n")).map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? [String: Any])
        }
    }

    private static func echo(_ request: JSONRPCRequest) -> JSONRPCResponse? {
        request.id.map { JSONRPCResponse(id: $0, result: .object(["method": .string(request.method)]), error: nil) }
    }

    func testRequestsAreAnsweredInOrderAndNotificationsAreNot() throws {
        let seen = OSAllocatedUnfairLock<[String]>(initialState: [])
        let port = try serve { request, _ in
            seen.withLock { $0.append(request.method) }
            return Self.echo(request)
        }
        let answers = try talk([
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":"b","method":"tools/list"}"#], through: bridge(port: port))
        XCTAssertEqual(answers.map { ($0["result"] as? [String: String])?["method"] }, ["initialize", "tools/list"])
        XCTAssertEqual(answers.first?["id"] as? Int, 1)
        XCTAssertEqual(answers.last?["id"] as? String, "b")
        XCTAssertEqual(seen.withLock { $0 }, ["initialize", "notifications/initialized", "tools/list"])
    }

    func testProgressComesBeforeTheAnswerAndALineSeparatorInATextStays() throws {
        let port = try serve { request, call in
            call.report(progress: 1, total: 2, message: "half")
            return JSONRPCResponse(id: request.id, result: .object(["text": .string("a\u{2028}b")]), error: nil)
        }
        let answers = try talk([
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"tap","_meta":{"progressToken":"p"}}}"#],
            through: bridge(port: port))
        XCTAssertEqual(answers.count, 2)
        XCTAssertEqual(answers.first?["method"] as? String, "notifications/progress")
        XCTAssertEqual((answers.last?["result"] as? [String: String])?["text"], "a\u{2028}b")
    }

    /// The endpoint learns which app of this Mac a call comes from, and tells two sessions of it apart.
    func testTheAgentIsToldWhichAppAndWhichSessionACallComesFrom() throws {
        let clients = OSAllocatedUnfairLock<[LocalClient?]>(initialState: [])
        let port = try serve { request, call in
            clients.withLock { $0.append(call.localClient) }
            return Self.echo(request)
        }
        let hello = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"météo-code","version":"1"}}}"#
        let list = #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#
        _ = try talk([hello, list], through: bridge(port: port))
        _ = try talk([list], through: bridge(port: port))
        let seen = clients.withLock { $0.compactMap { $0 } }
        XCTAssertEqual(seen.map(\.name), ["météo-code", "météo-code", nil])
        XCTAssertEqual(seen[0].session, seen[1].session)
        XCTAssertNotEqual(seen[1].session, seen[2].session)
        XCTAssertNil(LocalClientHeaders.client(in: ["mirroir-client-session": "mine", "mirroir-client-name": "x"]))
    }

    func testTheStatelessRevisionGetsItsHeaders() throws {
        let port = try serve { request, _ in Self.echo(request) }
        let answers = try talk([
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"météo","_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}}}"#],
            through: bridge(port: port))
        XCTAssertNil(answers.first?["error"], "\(answers)")
        XCTAssertNotNil(answers.first?["result"])
    }

    /// The endpoint hears of a cancel by the connection closing; the client gets no answer to that request.
    func testACancelReachesTheCallThatRuns() throws {
        let running = expectation(description: "running")
        let cancelled = expectation(description: "cancelled")
        let port = try serve { request, call in
            guard request.method == "tools/call" else { return Self.echo(request) }
            running.fulfill()
            let deadline = Date().addingTimeInterval(10)
            while !call.isCancelled, Date() < deadline { usleep(10_000) }
            if call.isCancelled { cancelled.fulfill() }
            return Self.echo(request)
        }
        let input = Pipe()
        let output = Pipe()
        let done = expectation(description: "bridge ended")
        let bridge = bridge(port: port)
        Thread.detachNewThread {
            bridge.run(input: input.fileHandleForReading, output: output.fileHandleForWriting)
            try? output.fileHandleForWriting.close()
            done.fulfill()
        }
        func send(_ line: String) { input.fileHandleForWriting.write(Data((line + "\n").utf8)) }
        send(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"tap"}}"#)
        send(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"swipe"}}"#)
        send(#"{"jsonrpc":"2.0","id":3,"method":"ping"}"#)
        wait(for: [running], timeout: 10)
        send(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":2}}"#)
        send(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#)
        try input.fileHandleForWriting.close()
        wait(for: [cancelled, done], timeout: 10)
        let answers = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(answers.split(separator: "\n").count, 1, answers)
        XCTAssertTrue(answers.contains(#""id":3"#), answers)
    }

    func testAnAgentThatIsNotThereIsSaidOnceTheWaitIsOver() throws {
        let port = try serve { _, _ in nil }
        servers.removeLast().stop()
        let answers = try talk([#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#, #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#],
                               through: bridge(port: port))
        XCTAssertEqual(answers.count, 1)
        XCTAssertEqual((answers.first?["error"] as? [String: Any])?["message"] as? String,
                       AgentBridge.Failure.notRunning.localizedDescription)
    }

    /// The wait is for an agent that is starting: a client with many messages does not wait for it again and again.
    func testOnlyTheFirstMessageWaitsForAnAgentThatIsNotThere() throws {
        let port = try serve { _, _ in nil }
        servers.removeLast().stop()
        let started = Date()
        let answers = try talk((1...5).map { #"{"jsonrpc":"2.0","id":\#($0),"method":"ping"}"# },
                               through: bridge(port: port, startWait: 2))
        XCTAssertEqual(answers.count, 5)
        XCTAssertLessThan(Date().timeIntervalSince(started), 6)
    }

    /// Sent again, a tap would land twice. The connection is one the client already used, which is when
    /// an HTTP client is tempted to try again by itself.
    func testACallTheAgentReadAndDroppedIsNeverSentAgain() throws {
        let agent = try DroppingAgent()
        defer { agent.stop() }
        let answers = try talk([
            #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"tap"}}"#], through: bridge(port: agent.port, startWait: 5))
        XCTAssertEqual(answers.count, 2)
        XCTAssertNotNil(answers.first?["result"])
        XCTAssertNotNil(answers.last?["error"], "\(answers)")
        XCTAssertEqual(agent.calls, 1)
    }

    func testAnAgentThatStartsLateIsWaitedFor() throws {
        let port = try serve { _, _ in nil }
        servers.removeLast().stop()
        // The bridge runs on a thread of its own, so the agent can start on this one.
        let answered = expectation(description: "answered")
        let output = Pipe()
        let input = Pipe()
        input.fileHandleForWriting.write(Data((#"{"jsonrpc":"2.0","id":1,"method":"ping"}"# + "\n").utf8))
        try input.fileHandleForWriting.close()
        let bridge = bridge(port: port, startWait: 15)
        Thread.detachNewThread {
            bridge.run(input: input.fileHandleForReading, output: output.fileHandleForWriting)
            try? output.fileHandleForWriting.close()
            answered.fulfill()
        }
        usleep(700_000)
        _ = try serve(port: port) { request, _ in Self.echo(request) }
        wait(for: [answered], timeout: 15)
        let answers = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertTrue(answers.contains("result"), answers)
    }

    func testAWrongTokenAndAMissingAgentAreErrorsTheClientCanShow() throws {
        let port = try serve { request, _ in Self.echo(request) }
        let refused = try talk([#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#],
                               through: bridge(port: port, token: String(repeating: "b", count: 64)))
        XCTAssertTrue(((refused.first?["error"] as? [String: Any])?["message"] as? String)?.contains("401") == true, "\(refused)")
        let missing = try talk([#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#, "not json"],
                               through: AgentBridge { throw ConnectCommand.Failure.notInstalled })
        XCTAssertEqual((missing.first?["error"] as? [String: Any])?["message"] as? String,
                       ConnectCommand.Failure.notInstalled.localizedDescription)
        XCTAssertEqual((missing.last?["error"] as? [String: Any])?["code"] as? Int, StdioLineClassifier.parseErrorCode)
    }
}

/// A server that answers a `ping` and keeps the connection, and closes it on a `tools/call` once it has read it.
private final class DroppingAgent: @unchecked Sendable {
    // @unchecked Sendable: `received` is guarded by `lock`; the rest is set once.
    private let lock = NSLock()
    private var received = 0
    private let listener: Int32
    let port: UInt16

    var calls: Int { lock.withLock { received } }

    init() throws {
        listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr(LoopbackListener.host)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { [listener] pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, size) == 0 && listen(listener, 8) == 0 && getsockname(listener, $0, &size) == 0
            }
        }
        guard bound else { throw POSIXError(.EADDRNOTAVAIL) }
        port = UInt16(bigEndian: address.sin_port)
        let listener = listener
        Thread.detachNewThread { [self] in
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { return }
                Thread.detachNewThread { [self] in serve(client) }
            }
        }
    }

    func stop() { close(listener) }

    private func serve(_ client: Int32) {
        defer { close(client) }
        var text = ""
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(client, &buffer, buffer.count)
            guard count > 0 else { return }
            text += String(decoding: buffer[..<count], as: UTF8.self)
            if text.contains("tools/call"), text.hasSuffix("}") {
                lock.withLock { received += 1 }
                return
            }
            if text.contains("ping"), text.hasSuffix("}") {
                text = ""
                let body = #"{"jsonrpc":"2.0","id":1,"result":{}}"#
                let reply = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n" + body
                _ = reply.withCString { write(client, $0, strlen($0)) }
            }
        }
    }
}
