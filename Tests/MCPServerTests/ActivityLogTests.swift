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
// ABOUTME: Tests for ActivityLog: what an entry records (and never records), the day files and their pruning.
// ABOUTME: A server test checks that a real tools/call lands in the throwaway home's activity directory.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class ActivityLogTests: XCTestCase {

    private var scratch: String!

    override func setUp() {
        super.setUp()
        scratch = NSTemporaryDirectory() + "activity-\(UUID().uuidString)"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: scratch)
        super.tearDown()
    }

    private func okResponse(isError: Bool = false) -> JSONRPCResponse {
        JSONRPCResponse(id: .number(1), result: .object([
            "content": .array([.object(["type": .string("text"), "text": .string("Typed hunter2")])]),
            "isError": .bool(isError),
        ]), error: nil)
    }

    private func lines(in directory: String, day: String) throws -> [String] {
        let text = try String(contentsOfFile: directory + "/" + day + ".jsonl", encoding: .utf8)
        return text.split(separator: "\n").map(String.init)
    }

    // MARK: - Entries

    func testAnEntryKeepsNamesAndNeverValues() throws {
        let entry = ActivityLog.entry(
            tool: "type_text",
            arguments: ["text": .string("hunter2"), "target": .string("iphone"), "clear": .bool(true)],
            response: okResponse(), durationMs: 42, now: Date(timeIntervalSince1970: 0), by: .owner, pid: 7)
        XCTAssertEqual(entry.arguments, ["clear", "target", "text"])
        XCTAssertEqual(entry.outcome, "ok")
        let encoded = String(decoding: try JSONEncoder().encode(entry), as: UTF8.self)
        XCTAssertFalse(encoded.contains("hunter2"), "a typed value or the reply's text is never logged")
        XCTAssertFalse(encoded.contains("iphone"), "a target is an argument value too")
    }

    func testOutcomes() {
        let now = Date()
        XCTAssertEqual(ActivityLog.entry(tool: "tap", arguments: [:], response: okResponse(isError: true),
                                         durationMs: 1, now: now, by: .owner).outcome, "error")
        let rejected = JSONRPCResponse(id: .number(1), result: nil,
                                       error: JSONRPCError(code: -32602, message: "Unknown tool: x"))
        XCTAssertEqual(ActivityLog.entry(tool: "x", arguments: [:], response: rejected,
                                         durationMs: 1, now: now, by: .owner).outcome, "rejected")
    }

    // MARK: - Files

    func testEntriesAppendToTheDayFile() throws {
        let now = Date()
        for tool in ["tap", "swipe"] {
            ActivityLog.append(ActivityLog.entry(tool: tool, arguments: [:], response: okResponse(),
                                                 durationMs: 3, now: now, by: .owner),
                               now: now, directory: scratch, retentionDays: 14)
        }
        let written = try lines(in: scratch, day: ActivityLog.dayName(now))
        XCTAssertEqual(written.count, 2)
        let decoded = try written.map { try JSONDecoder().decode(ActivityLog.Entry.self, from: Data($0.utf8)) }
        XCTAssertEqual(decoded.map(\.tool), ["tap", "swipe"])
    }

    func testPruningDeletesOnlyDaysPastTheRetention() throws {
        try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        let now = Date()
        let old = ActivityLog.dayName(try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -20, to: now)))
        let recent = ActivityLog.dayName(try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -3, to: now)))
        for name in [old + ".jsonl", recent + ".jsonl", "notes.jsonl", "readme.txt"] {
            FileManager.default.createFile(atPath: scratch + "/" + name, contents: Data())
        }
        ActivityLog.prune(directory: scratch, keepingDays: 14, now: now)
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: scratch))
        XCTAssertEqual(left, [recent + ".jsonl", "notes.jsonl", "readme.txt"])
    }

    // MARK: - The server

    func testAToolCallIsRecorded() throws {
        let policy = PermissionPolicy(skipPermissions: true, config: nil)
        let server = MCPServer(policy: policy, transport: .stdio)
        let registry = makeTestRegistry(bridge: StubBridge(), input: StubInput(), describer: StubDescriber())
        MirroirMCP.registerTapTools(server: server, registry: registry, policy: policy)
        let marker = "activity-marker-\(UUID().uuidString)"
        let request = JSONRPCRequest(
            jsonrpc: "2.0", id: .number(1), method: "tools/call",
            params: .object(["name": .string("tap"),
                             "arguments": .object(["x": .number(10), "y": .number(20),
                                                   "target": .string(marker)])]))
        _ = server.handleRequest(request)
        let day = ActivityLog.dayName(Date())
        let written = try lines(in: ActivityLog.directory, day: day)
        XCTAssertFalse(written.contains { $0.contains(marker) }, "the target's value is never written")
        let mine = try written.map { try JSONDecoder().decode(ActivityLog.Entry.self, from: Data($0.utf8)) }
            .filter { $0.tool == "tap" && $0.arguments == ["target", "x", "y"] }
        XCTAssertFalse(mine.isEmpty, "the call is recorded by its names")
    }

    func testALineSaysWhoCalled() throws {
        let policy = PermissionPolicy(skipPermissions: true, config: nil)
        let server = MCPServer(policy: policy, transport: .stdio)
        let registry = makeTestRegistry(bridge: StubBridge(), input: StubInput(), describer: StubDescriber())
        MirroirMCP.registerTapTools(server: server, registry: registry, policy: policy)
        // An argument name no other test uses finds these lines among the day's.
        let marker = "who-\(UUID().uuidString)"
        let request = JSONRPCRequest(
            jsonrpc: "2.0", id: .number(1), method: "tools/call",
            params: .object(["name": .string("tap"), "arguments": .object([marker: .number(1)])]))
        _ = server.handleRequest(request)
        _ = server.handleRequest(request, call: MCPCallControl(caller: "g1", callerRules: { .everything }))
        let mine = try lines(in: ActivityLog.directory, day: ActivityLog.dayName(Date()))
            .map { try JSONDecoder().decode(ActivityLog.Entry.self, from: Data($0.utf8)) }
            .filter { $0.arguments == [marker] }
        XCTAssertEqual(mine.map(\.by), ["owner", "app:g1"])
        XCTAssertEqual(ToolCaller.viewer.activityName, "viewer")
    }
}
