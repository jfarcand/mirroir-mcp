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
// ABOUTME: Tests that a client sending its request a byte at a time cannot hold a connection past the head deadline
// ABOUTME: or the body's minimum rate, so connections that trickle never keep the next client out.

import Foundation
import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class NetworkHTTPSlowClientTests: XCTestCase {

    private var server: NetworkHTTPServer?
    private var tricklers: [Trickler] = []

    override func tearDown() {
        tricklers.forEach { $0.stop() }
        tricklers = []
        server?.stop()
        server = nil
    }

    /// Sends `opening`, then one byte of `drip` every `interval`, on a thread of its own, until stopped.
    /// Its socket never raises SIGPIPE: the server closing it ends the writes, not the test process.
    private final class Trickler: @unchecked Sendable {
        private let descriptor: Int32
        private let lock = NSLock()
        private var running = true

        init(port: UInt16, opening: String, drip: String, interval: TimeInterval) throws {
            descriptor = socket(AF_INET, SOCK_STREAM, 0)
            var on: Int32 = 1
            setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard connected == 0 else { throw RFBTestError.truncated("connect failed") }
            write(opening)
            Thread.detachNewThread { [self] in
                while lock.withLock({ running }) {
                    Thread.sleep(forTimeInterval: interval)
                    write(drip)
                }
                close(descriptor)
            }
        }

        private func write(_ text: String) {
            _ = Array(text.utf8).withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        }

        func stop() { lock.withLock { running = false } }
    }

    /// Limits where silence alone never closes a trickling connection: the idle limit is longer than a drip.
    private func start(head: TimeInterval?, minimumBodyRate: Int?) throws -> UInt16 {
        var limits = NetworkHTTPServer.ConnectionLimits(establish: nil, idle: 0.5, maxConnections: 2,
                                                        maxPerAddress: nil)
        limits.head = head
        limits.minimumBodyRate = minimumBodyRate
        limits.bodyGrace = 1
        let listener = NetworkHTTPServer(mode: .loopback(port: 0), limits: limits) { _ in }
        try listener.start(responder: HTTPResponder(
            refuse: { _, _ in nil },
            respond: { request, _ in .whole(.text(200, "http \(request.path)")) }))
        server = listener
        return try XCTUnwrap(listener.boundPort)
    }

    /// Whether a new connection is served within `deadline` seconds.
    private func isServed(on port: UInt16, within deadline: TimeInterval) throws -> Bool {
        let end = Date().addingTimeInterval(deadline)
        repeat {
            let client = try SocketClient(port: port, timeoutSeconds: 2)
            client.send("GET /page HTTP/1.1\r\nHost: x\r\n\r\n")
            if let head = try? client.responseHead(), head.hasPrefix("HTTP/1.1 200 ") { return true }
            usleep(100_000)
        } while Date() < end
        return false
    }

    func testHeadsSentAByteAtATimeAreClosedAtTheHeadDeadline() throws {
        let port = try start(head: 1, minimumBodyRate: nil)
        for _ in 0..<2 {
            tricklers.append(try Trickler(port: port, opening: "GET /page HTTP/1.1\r\nX-Slow: ", drip: "a",
                                          interval: 0.2))
        }
        XCTAssertFalse(try isServed(on: port, within: 0.4), "the two trickling connections hold every place")
        XCTAssertTrue(try isServed(on: port, within: 3), "the head deadline does not move as bytes trickle in")
    }

    func testABodySentBelowTheMinimumRateIsClosed() throws {
        let port = try start(head: 1, minimumBodyRate: 1_000)
        for _ in 0..<2 {
            tricklers.append(try Trickler(port: port, opening: "POST /page HTTP/1.1\r\nContent-Length: 1000\r\n\r\n",
                                          drip: "b", interval: 0.2))
        }
        XCTAssertFalse(try isServed(on: port, within: 0.4), "the two slow bodies hold every place")
        XCTAssertTrue(try isServed(on: port, within: 4), "a body slower than the minimum rate is given up on")
    }

    func testTheBodyDeadlineGrowsWithTheDeclaredLength() {
        var limits = NetworkHTTPServer.ConnectionLimits.none
        XCTAssertNil(limits.bodyDeadline(forLength: 10), "no rate sets no deadline")
        limits.minimumBodyRate = 1_000
        XCTAssertEqual(limits.bodyDeadline(forLength: 0), TimeInterval(TimingConstants.serveBodyGraceSeconds))
        XCTAssertEqual(limits.bodyDeadline(forLength: 5_000), TimeInterval(TimingConstants.serveBodyGraceSeconds) + 5)
    }

    func testThePublicListenerSetsBothLimits() {
        let limits = PublicServe.connectionLimits
        XCTAssertEqual(limits.head, TimeInterval(EnvConfig.servePublicHeadTimeoutSeconds))
        XCTAssertEqual(limits.minimumBodyRate, EnvConfig.servePublicMinimumBodyBytesPerSecond)
        XCTAssertLessThan(limits.head ?? .infinity, NetworkHTTPServer.readTimeout)
    }
}
