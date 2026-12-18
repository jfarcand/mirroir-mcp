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
// ABOUTME: Tests how a full public listener makes room: a newcomer from an address holding fewer connections closes a
// ABOUTME: busier address's idle one, and a connection that proved an access token is never closed for it.

import Foundation
import Network
import os
import XCTest
@testable import mirroir_mcp

final class NetworkHTTPEvictionTests: XCTestCase {

    private typealias Held = NetworkHTTPServer.ConnectionEviction.Held

    // MARK: - The choice

    func testTheBusiestAddressGivesUpItsLongestIdleConnection() {
        let held = [Held(address: "a", idleSince: 5, protected: false),
                    Held(address: "b", idleSince: 1, protected: false),
                    Held(address: "a", idleSince: 2, protected: false),
                    Held(address: "a", idleSince: 9, protected: false)]
        XCTAssertEqual(NetworkHTTPServer.ConnectionEviction.victim(for: "c", among: held), 2)
    }

    func testAConnectionThatProvedATokenIsNeverChosen() {
        let held = [Held(address: "a", idleSince: 1, protected: true),
                    Held(address: "a", idleSince: 2, protected: true),
                    Held(address: "b", idleSince: 3, protected: false)]
        XCTAssertNil(NetworkHTTPServer.ConnectionEviction.victim(for: "b", among: held),
                     "the busier address holds only protected connections, and b holds as many open ones as itself")
        XCTAssertEqual(NetworkHTTPServer.ConnectionEviction.victim(for: "c", among: held), 2)
    }

    func testANewcomerHoldingAsManyAsTheBusiestClosesNothing() {
        let held = [Held(address: "a", idleSince: 1, protected: false),
                    Held(address: "b", idleSince: 2, protected: false)]
        XCTAssertNil(NetworkHTTPServer.ConnectionEviction.victim(for: "a", among: held))
    }

    // MARK: - On the listener

    private var stub: HTTPSTestStub?
    private let tokens = OSAllocatedUnfairLock(initialState: 0)

    override func tearDown() {
        stub?.stop()
        stub = nil
    }

    /// A listener of four places, three per address. A head carrying the
    /// bearer `good` proves an access token.
    private func start() throws -> UInt16 {
        let tokens = self.tokens
        let listener = try HTTPSTestStub(
            relayed: nil,
            limits: .init(establish: nil, idle: nil, maxConnections: 4, maxPerAddress: 3),
            refuse: { request, report in
                if request.headers["authorization"] == "Bearer good" {
                    report.authenticated()
                    tokens.withLock { $0 += 1 }
                }
                return nil
            },
            respond: { _, _ in .text(200, "served") })
        stub = listener
        return listener.port
    }

    /// A connection from `host` whose head is in and whose body never comes.
    private func hold(_ port: UInt16, from host: String, token: Bool) throws -> TLSTestClient {
        let client = try TLSTestClient(port: port, host: host)
        let bearer = token ? "Authorization: Bearer good\r\n" : ""
        client.send("POST /mcp HTTP/1.1\r\nHost: x\r\n\(bearer)Content-Length: 5\r\n\r\n")
        return client
    }

    /// A connection from `host` that holds a place and sends nothing.
    private func idle(_ port: UInt16, from host: String) throws -> TLSTestClient {
        try TLSTestClient(port: port, host: host)
    }

    private func awaitTokens(_ count: Int) {
        let end = Date().addingTimeInterval(TLSTestClient.timeout)
        while tokens.withLock({ $0 }) < count, Date() < end { usleep(20_000) }
    }

    private func served(_ client: TLSTestClient, body: String = "") -> Bool {
        client.send(body)
        return client.readUntilClosed().hasPrefix("HTTP/1.1 200 ")
    }

    func testConnectionsThatProvedATokenSurviveAFlood() throws {
        let port = try start()
        let owner = try (0..<3).map { _ in try hold(port, from: "::1", token: true) }
        awaitTokens(3)
        _ = try idle(port, from: "127.0.0.1")
        for _ in 0..<5 {
            let flood = try TLSTestClient(port: port, host: "127.0.0.1")
            flood.send("GET /page HTTP/1.1\r\nHost: x\r\n\r\n")
            XCTAssertTrue(flood.readUntilClosed().hasPrefix("HTTP/1.1 503 "), "nothing may be closed for it")
        }
        XCTAssertTrue(owner.allSatisfy { served($0, body: "hello") }, "every proved connection is still served")
    }

    func testAFreshClientTakesTheLongestIdlePlaceOfTheBusiestAddress() throws {
        let port = try start()
        let oldest = try idle(port, from: "127.0.0.1")
        usleep(50_000)
        let others = try (0..<2).map { _ in try idle(port, from: "127.0.0.1") }
        let owner = try hold(port, from: "::1", token: true)
        awaitTokens(1)
        let fresh = try TLSTestClient(port: port, host: "::1")
        XCTAssertTrue(served(fresh, body: "GET /page HTTP/1.1\r\nHost: x\r\n\r\n"), "a fresh client gets in")
        XCTAssertEqual(oldest.readUntilClosed(), "", "the longest-idle connection was closed for it, unanswered")
        XCTAssertTrue(served(owner, body: "hello"))
        XCTAssertEqual(others.count, 2)
    }
}
