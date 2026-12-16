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
// ABOUTME: Tests for the ALPN router of serve --relay: validators reach the responder only while it is bound, everything
// ABOUTME: else reaches the public listener with its PROXY header, and every byte written is reported written once.

import XCTest
@testable import mirroir_mcp

final class RelayALPNRouterTests: XCTestCase {

    /// The events one routed stream reported, in order.
    private final class Events: @unchecked Sendable {
        // @unchecked Sendable: `list` is guarded by `lock`.
        private let lock = NSLock()
        private var list: [LocalTargetEvent] = []

        func add(_ event: LocalTargetEvent) { lock.withLock { list.append(event) } }
        var all: [LocalTargetEvent] { lock.withLock { list } }

        var received: [UInt8] {
            all.flatMap { event -> [UInt8] in
                if case .bytes(let bytes) = event { return bytes }
                return []
            }
        }

        var written: Int {
            all.reduce(0) { total, event in
                if case .wrote(let count) = event { return total + count }
                return total
            }
        }

        func wait(until condition: ([LocalTargetEvent]) -> Bool, timeout: TimeInterval = 5) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition(all) { return true }
                usleep(10_000)
            }
            return condition(all)
        }
    }

    private let preface: [UInt8] = Array("PROXY-HEADER".utf8)

    private func open(_ target: RelayALPNRoutingTarget, events: Events) -> any LocalTargetConnection {
        target.connect(preface: preface) { events.add($0) }
    }

    /// Read until `count` bytes came back or the wait ends.
    private func readBack(_ connection: any LocalTargetConnection, events: Events, count: Int) {
        let deadline = Date().addingTimeInterval(5)
        while events.received.count < count, Date() < deadline {
            let before = events.all.count
            connection.read(max: 65_536)
            _ = events.wait(until: { $0.count > before }, timeout: 1)
        }
    }

    func testDestinationsFollowTheOfferedProtocols() {
        XCTAssertNil(RelayALPNRoutingConnection.destination(of: .needMore))
        XCTAssertEqual(RelayALPNRoutingConnection.destination(of: .notClientHello), .publicListener)
        XCTAssertEqual(RelayALPNRoutingConnection.destination(of: TLSClientHelloParser.parse(TLSClientHelloFixtures.opensslACME)),
                       .challengeResponder)
        XCTAssertEqual(RelayALPNRoutingConnection.destination(of: TLSClientHelloParser.parse(TLSClientHelloFixtures.curlHTTP2)),
                       .publicListener)
        // Offering acme-tls/1 beside another protocol is not a validator.
        let mixed = TLSClientHelloParser.Result.clientHello(.init(applicationProtocols: ["h2", "acme-tls/1"], serverName: nil))
        XCTAssertEqual(RelayALPNRoutingConnection.destination(of: mixed), .publicListener)
    }

    func testAValidatorReachesTheResponderWithoutAProxyHeader() throws {
        let publicListener = try EchoListener()
        let responder = try EchoListener()
        defer { publicListener.stop(); responder.stop() }
        let routes = RelayStreamRoutes(publicListener: publicListener.port)
        routes.setChallenge(responder.port)
        let events = Events()
        let connection = open(RelayALPNRoutingTarget(routes: routes), events: events)
        let hello = TLSClientHelloFixtures.opensslACME
        // In two writes, as two DATA frames would bring it.
        connection.write(Array(hello.prefix(40)))
        connection.write(Array(hello.dropFirst(40)))
        readBack(connection, events: events, count: hello.count)
        XCTAssertEqual(events.received, hello, "the responder got the hello and nothing before it")
        XCTAssertEqual(events.all.first, .connected)
        XCTAssertEqual(events.written, hello.count, "every byte is reported written exactly once")
        XCTAssertEqual(responder.connectionCount, 1)
        XCTAssertEqual(publicListener.connectionCount, 0)
        connection.close(graceful: false)
    }

    func testAValidatorIsRefusedWhileNoAuthorizationIsPending() throws {
        let publicListener = try EchoListener()
        defer { publicListener.stop() }
        let events = Events()
        let connection = open(RelayALPNRoutingTarget(routes: RelayStreamRoutes(publicListener: publicListener.port)),
                              events: events)
        connection.write(TLSClientHelloFixtures.opensslACME)
        XCTAssertTrue(events.wait(until: { $0.contains(.failed) }))
        XCTAssertEqual(publicListener.connectionCount, 0)
    }

    func testAnyOtherClientReachesThePublicListenerAfterItsProxyHeader() throws {
        let publicListener = try EchoListener()
        let responder = try EchoListener()
        defer { publicListener.stop(); responder.stop() }
        let routes = RelayStreamRoutes(publicListener: publicListener.port)
        routes.setChallenge(responder.port)
        let events = Events()
        let connection = open(RelayALPNRoutingTarget(routes: routes), events: events)
        let hello = TLSClientHelloFixtures.curlHTTP2
        connection.write(hello)
        readBack(connection, events: events, count: preface.count + hello.count)
        XCTAssertEqual(events.received, preface + hello)
        XCTAssertEqual(events.written, hello.count)
        XCTAssertEqual(responder.connectionCount, 0)
        connection.close(graceful: false)
    }

    func testBytesThatAreNotTLSGoToThePublicListenerAtOnce() throws {
        let publicListener = try EchoListener()
        defer { publicListener.stop() }
        let events = Events()
        let connection = open(RelayALPNRoutingTarget(routes: RelayStreamRoutes(publicListener: publicListener.port)),
                              events: events)
        let request = Array("GET / HTTP/1.1\r\n\r\n".utf8)
        connection.write(request)
        readBack(connection, events: events, count: preface.count + request.count)
        XCTAssertEqual(events.received, preface + request)
        connection.close(graceful: false)
    }

    func testASilentClientGoesToThePublicListenerAfterTheHelloTimeout() throws {
        let publicListener = try EchoListener()
        defer { publicListener.stop() }
        var target = RelayALPNRoutingTarget(routes: RelayStreamRoutes(publicListener: publicListener.port))
        target.helloTimeout = 0.2
        let events = Events()
        let connection = open(target, events: events)
        let deadline = Date().addingTimeInterval(5)
        while publicListener.connectionCount == 0, Date() < deadline { usleep(10_000) }
        XCTAssertEqual(publicListener.connectionCount, 1, "its own handshake timeout then applies")
        connection.close(graceful: false)
    }

    func testStreamsAreRefusedUntilThePublicListenerIsBound() {
        let events = Events()
        let connection = open(RelayALPNRoutingTarget(routes: RelayStreamRoutes()), events: events)
        connection.write(TLSClientHelloFixtures.curlHTTP2)
        XCTAssertTrue(events.wait(until: { $0.contains(.failed) }))
    }
}
