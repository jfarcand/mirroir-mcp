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
// ABOUTME: Tests the connection caps of NetworkHTTPServer: the listener's own total, and the share one client address
// ABOUTME: may hold, so that one address cannot take every place and lock the other clients out.

import Network
import XCTest
@testable import mirroir_mcp

final class NetworkHTTPAddressShareTests: XCTestCase {

    private var server: NetworkHTTPServer?

    override func tearDown() {
        server?.stop()
        server = nil
    }

    private let request = "GET /page HTTP/1.1\r\nHost: x\r\n\r\n"
    /// A request whose head never ends: its connection holds a place.
    private let unfinished = "GET /page HTTP/1.1\r\n"

    private func start(_ limits: NetworkHTTPServer.ConnectionLimits) throws -> UInt16 {
        let listener = NetworkHTTPServer(mode: .loopback(port: 0), limits: limits) { _ in }
        try listener.start(responder: HTTPResponder(
            refuse: { _, _ in nil },
            respond: { request, _ in .whole(.text(200, "http \(request.path)")) }))
        server = listener
        return try XCTUnwrap(listener.boundPort)
    }

    /// Whether a new connection is served, asked until `deadline` seconds have passed:
    /// the listener learns that another connection closed a moment after it did.
    private func isServed(on port: UInt16, within deadline: TimeInterval = 3) throws -> Bool {
        let end = Date().addingTimeInterval(deadline)
        repeat {
            let client = try SocketClient(port: port, timeoutSeconds: 2)
            client.send(request)
            if let head = try? client.responseHead(), head.hasPrefix("HTTP/1.1 200 ") { return true }
            usleep(50_000)
        } while Date() < end
        return false
    }

    func testAnAddressThatHoldsItsShareIsClosedWithoutAnAnswerUntilItGivesAPlaceBack() throws {
        let port = try start(.init(establish: nil, idle: nil, maxConnections: 16, maxPerAddress: 2))
        var held: [SocketClient] = []
        for _ in 0..<2 {
            let client = try SocketClient(port: port)
            client.send(unfinished)
            held.append(client)
        }
        XCTAssertFalse(try isServed(on: port, within: 0.5), "the address holds its two places")
        let refused = try SocketClient(port: port, timeoutSeconds: 2)
        refused.send(request)
        XCTAssertThrowsError(try refused.responseHead(), "closed without an answer, not answered 503")

        held.removeLast()
        XCTAssertTrue(try isServed(on: port), "a closed connection gives its place back")
    }

    func testAServedRequestGivesItsPlaceBack() throws {
        let port = try start(.init(establish: nil, idle: nil, maxConnections: 16, maxPerAddress: 2))
        for round in 0..<6 {
            XCTAssertTrue(try isServed(on: port), "request \(round)")
        }
    }

    func testTheTotalComesFromTheLimitsAndOnePastItIsAnswered503() throws {
        let port = try start(.init(establish: nil, idle: nil, maxConnections: 2, maxPerAddress: nil))
        var held: [SocketClient] = []
        for _ in 0..<2 {
            let client = try SocketClient(port: port)
            client.send(unfinished)
            held.append(client)
        }
        let extra = try SocketClient(port: port)
        extra.send(request)
        XCTAssertTrue(try extra.responseHead().hasPrefix("HTTP/1.1 503 "))
        XCTAssertEqual(held.count, 2)
    }

    func testAListenerWithoutAShareServesOneAddressUpToItsTotal() throws {
        let port = try start(.none)
        var held: [SocketClient] = []
        for _ in 0..<(NetworkHTTPServer.maxConnections - 1) {
            let client = try SocketClient(port: port)
            client.send(unfinished)
            held.append(client)
        }
        XCTAssertTrue(try isServed(on: port), "the loopback listener counts its total only")
        XCTAssertEqual(held.count, NetworkHTTPServer.maxConnections - 1)
    }

    func testPlacesAreCountedByIPv4AddressAndByIPv6Slash64() {
        var shares = NetworkHTTPServer.AddressShares()
        let first = shares.take(for: "203.0.113.7", limit: 2)
        XCTAssertNotNil(first)
        XCTAssertNotNil(shares.take(for: "::ffff:203.0.113.7", limit: 2), "the IPv4-mapped form is the same address")
        XCTAssertNil(shares.take(for: "203.0.113.7", limit: 2))
        XCTAssertNotNil(shares.take(for: "203.0.113.8", limit: 2), "another address has its own share")

        XCTAssertNotNil(shares.take(for: "2001:db8:1:2::1", limit: 1))
        XCTAssertNil(shares.take(for: "2001:db8:1:2:ffff::9", limit: 1), "the same /64 is one client")
        XCTAssertNotNil(shares.take(for: "2001:db8:1:3::1", limit: 1), "another /64 is another")
        XCTAssertEqual(shares.addressCount, 4)

        if let first { shares.give(first) }
        XCTAssertNotNil(shares.take(for: "203.0.113.7", limit: 2), "a place given back can be taken again")
        shares.give("203.0.113.8")
        shares.give("203.0.113.8")
        XCTAssertEqual(shares.addressCount, 3, "an address that holds nothing is forgotten, and is not counted below zero")
        XCTAssertNotNil(shares.take(for: "203.0.113.8", limit: 1))
    }
}
