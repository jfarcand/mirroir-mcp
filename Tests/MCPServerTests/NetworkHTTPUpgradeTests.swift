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
// ABOUTME: Tests the head-time upgrade of NetworkHTTPServer: a refused switch is answered, an accepted one hands over the
// ABOUTME: connection with the bytes read past the head, and handed-over connections stop counting against the cap.

import Network
import os
import XCTest
@testable import mirroir_mcp

final class NetworkHTTPUpgradeTests: XCTestCase {

    private var server: NetworkHTTPServer?

    override func tearDown() {
        server?.stop()
        server = nil
    }

    /// A listener that upgrades `/socket` by echoing what follows the head
    /// on the taken-over connection, refuses `/refused`, and answers the rest.
    private func start(taken: OSAllocatedUnfairLock<[NWConnection]>) throws -> UInt16 {
        let listener = NetworkHTTPServer(mode: .loopback(port: 0)) { _ in }
        try listener.start(responder: HTTPResponder(
            refuse: { _, _ in nil },
            respond: { request, _ in .whole(.text(200, "http \(request.path)")) },
            upgrade: { request, _ in
                switch request.path {
                case "/refused": return .refused(.text(403, "no"))
                case "/socket":
                    return .accepted { connection, leftover, _ in
                        taken.withLock { $0.append(connection) }
                        let reply = Data("SWITCHED ".utf8) + Data(leftover)
                        connection.send(content: reply, completion: .contentProcessed { _ in })
                    }
                default: return nil
                }
            }))
        server = listener
        return try XCTUnwrap(listener.boundPort)
    }

    func testAnAcceptedUpgradeGetsTheConnectionAndTheBytesPastTheHead() throws {
        let taken = OSAllocatedUnfairLock(initialState: [NWConnection]())
        let port = try start(taken: taken)
        let client = try SocketClient(port: port)
        client.send("GET /socket HTTP/1.1\r\nHost: x\r\n\r\nhello")
        XCTAssertEqual(String(decoding: try client.read("SWITCHED hello".utf8.count), as: UTF8.self), "SWITCHED hello")
        taken.withLock { $0.forEach { $0.cancel() } }
    }

    func testARefusedUpgradeIsAnsweredAndAnOrdinaryRequestStaysHTTP() throws {
        let port = try start(taken: OSAllocatedUnfairLock(initialState: []))
        let refused = try SocketClient(port: port)
        refused.send("GET /refused HTTP/1.1\r\nHost: x\r\n\r\n")
        XCTAssertTrue(try refused.responseHead().hasPrefix("HTTP/1.1 403 "))
        let plain = try SocketClient(port: port)
        plain.send("GET /page HTTP/1.1\r\nHost: x\r\n\r\n")
        XCTAssertTrue(try plain.responseHead().hasPrefix("HTTP/1.1 200 "))
    }

    func testHandedOverConnectionsDoNotFillTheCap() throws {
        let taken = OSAllocatedUnfairLock(initialState: [NWConnection]())
        let port = try start(taken: taken)
        var sockets: [SocketClient] = []
        for _ in 0...NetworkHTTPServer.maxConnections {
            let client = try SocketClient(port: port)
            client.send("GET /socket HTTP/1.1\r\nHost: x\r\n\r\n")
            _ = try client.read("SWITCHED ".utf8.count)
            sockets.append(client)
        }
        let plain = try SocketClient(port: port)
        plain.send("GET /page HTTP/1.1\r\nHost: x\r\n\r\n")
        XCTAssertTrue(try plain.responseHead().hasPrefix("HTTP/1.1 200 "), "the cap counts HTTP exchanges only")
        taken.withLock { $0.forEach { $0.cancel() } }
    }
}
