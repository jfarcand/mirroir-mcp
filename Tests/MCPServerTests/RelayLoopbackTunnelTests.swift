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
// ABOUTME: The relay tunnel over real sockets on loopback: URLSession to an in-test TLS WebSocket relay, streams to a TCP echo listener.
// ABOUTME: Proves what fakes cannot: TLS 1.3 only, the certificate rules, the upgrade's headers and statuses, and bytes end to end.

import Network
import XCTest
@testable import mirroir_mcp

final class RelayLoopbackTunnelTests: XCTestCase {

    private var server: RelayLoopbackServer?
    private var echo: EchoListener?
    private var client: RelayTunnelClient?

    override func tearDown() {
        client?.stop()
        server?.stop()
        echo?.stop()
        client = nil
        server = nil
        echo = nil
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 15, _ condition: () -> Bool,
                           file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { usleep(10_000) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)", file: file, line: line)
    }

    /// A relay that runs the handshake by its rules for a key it has enrolled.
    final class Handshaker: @unchecked Sendable {
        // @unchecked Sendable: every property is guarded by `lock`.
        private let lock = NSLock()
        private var relay: TestRelay
        private var hello: RelayTunnelFrame.Hello?
        /// Called with each frame after the handshake's own.
        var afterReady: (@Sendable (RelayTunnelFrame, RelayServerConnection) -> Void)?

        init(enrolled key: any RelayDeviceKey) {
            var relay = TestRelay()
            relay.relayHostname = "localhost"
            if let thumbprint = RelayTunnelSignature.thumbprint(publicKey: key.publicKey) {
                relay.enrolled.insert(thumbprint)
            }
            self.relay = relay
        }

        var limits: RelayTunnelFrame.Ready { lock.withLock { relay.limits } }

        func handle(_ frame: RelayTunnelFrame, _ connection: RelayServerConnection) {
            switch frame {
            case .hello(let hello):
                connection.send(lock.withLock { () -> RelayTunnelFrame in
                    self.hello = hello
                    return relay.challenge
                })
            case .auth(let auth):
                if let answer = lock.withLock({ hello.map { relay.answer(hello: $0, auth: auth) } }) {
                    connection.send(answer)
                }
            default:
                afterReady?(frame, connection)
            }
        }
    }

    private func startClient(_ server: RelayLoopbackServer, key: any RelayDeviceKey, localPort: UInt16,
                             trustTestRoot: Bool = true) throws -> Collected<RelayTunnelClient.Status> {
        let statuses = Collected<RelayTunnelClient.Status>()
        let setup = RelayTunnelSetup(
            endpoint: try RelayEndpoint(server.url), key: key,
            dependencies: .init(dialer: try RelayWebSocketDialer(trustedCAFile: trustTestRoot ? server.rootFile : nil),
                                localTarget: LoopbackLocalTarget(port: localPort),
                                scheduler: RelaySystemScheduler()),
            proxyHeader: false, random: { $0.upperBound })
        let client = RelayTunnelClient(setup: setup) { statuses.add($0) }
        self.client = client
        client.start()
        return statuses
    }

    func testAStreamCarriesBytesBothWaysAndHalfClosesOverRealSockets() throws {
        let key = InMemoryDeviceKey()
        let handshaker = Handshaker(enrolled: key)
        let server = try RelayLoopbackServer { connection in
            connection.onFrame = { frame, connection in handshaker.handle(frame, connection) }
        }
        self.server = server
        let echo = try EchoListener()
        self.echo = echo

        let statuses = try startClient(server, key: key, localPort: echo.port)
        waitUntil("READY") { statuses.values.contains(.ready(handshaker.limits)) }
        let relay = try XCTUnwrap(server.connections.first)
        XCTAssertEqual(relay.tlsVersion, .TLSv13)
        XCTAssertEqual(server.offeredSubprotocols, [[RelayTunnelLimits.subprotocol]])
        let headers = try XCTUnwrap(server.upgradeHeaderNames.first)
        XCTAssertTrue(headers.isDisjoint(with: ["authorization", "cookie"]),
                      "the upgrade carries no credential: \(headers)")
        guard case .hello(let hello)? = relay.frames.first else { return XCTFail("no HELLO") }
        XCTAssertEqual(hello.agent, RelayEndpoint.agent)

        // The client's first bytes travel as DATA; the echo listener stands in for serve's TLS listener.
        let payload = [UInt8]((0..<20_000).map { UInt8(truncatingIfNeeded: $0) })
        relay.send(.open(streamID: 1, TunnelHarness.open()))
        relay.send(.data(streamID: 1, Array(payload[..<16_384])))
        func echoed() -> [UInt8] {
            relay.frames.flatMap { frame -> [UInt8] in
                if case .data(1, let bytes) = frame { return bytes }
                return []
            }
        }
        func credit() -> Int {
            relay.frames.reduce(0) { total, frame in
                if case .window(1, let increment) = frame { return total + Int(increment) }
                return total
            }
        }
        waitUntil("the first window of bytes to come back") { echoed().count == 16_384 && credit() == 16_384 }
        // The connector returned the credit, so the relay may send the rest; it returns credit for the echo too.
        relay.send(.window(streamID: 1, increment: 16_384))
        relay.send(.data(streamID: 1, Array(payload[16_384...])))
        waitUntil("every byte to come back") { echoed() == payload }
        XCTAssertEqual(echo.connectionCount, 1)

        // Half-close: the relay's CLOSE becomes a FIN, the echo listener closes, and that FIN becomes a CLOSE.
        relay.send(.close(streamID: 1))
        waitUntil("the connector's CLOSE") { relay.frames.contains(.close(streamID: 1)) }

        // A second stream on the same tunnel, reset by the relay.
        relay.send(.open(streamID: 2, TunnelHarness.open()))
        relay.send(.data(streamID: 2, [1, 2, 3]))
        waitUntil("the second stream's echo") { relay.frames.contains(.data(streamID: 2, [1, 2, 3])) }
        relay.send(reset(2, .cancelled))

        // A stream for a name that is not this device's is refused without a connection.
        relay.send(.open(streamID: 3, TunnelHarness.open(sni: "other.relay.example")))
        waitUntil("the refusal") { relay.frames.contains(reset(3, .refusedStream)) }
        XCTAssertEqual(echo.connectionCount, 2)

        relay.send(.ping([1, 2, 3, 4, 5, 6, 7, 8]))
        waitUntil("the PONG") { relay.frames.contains(.pong([1, 2, 3, 4, 5, 6, 7, 8])) }

        client?.stop()
        waitUntil("GOAWAY and the close") { relay.frames.last == goaway(.noError, last: 3) && relay.isClosed }
        waitUntil("the stop") { statuses.values.last == .stopped(.shutdown) }
    }

    func testALocalTargetThatIsNotListeningResetsTheStream() throws {
        let key = InMemoryDeviceKey()
        let handshaker = Handshaker(enrolled: key)
        let server = try RelayLoopbackServer { connection in
            connection.onFrame = { frame, connection in handshaker.handle(frame, connection) }
        }
        self.server = server
        // A port that was bound a moment ago and is closed now.
        let unused = try EchoListener()
        let closedPort = unused.port
        unused.stop()
        usleep(200_000)

        let statuses = try startClient(server, key: key, localPort: closedPort)
        waitUntil("READY") { statuses.values.contains(.ready(handshaker.limits)) }
        let relay = try XCTUnwrap(server.connections.first)
        relay.send(.open(streamID: 1, TunnelHarness.open()))
        waitUntil("RESET(CONNECT_FAILED)") { relay.frames.contains(reset(1, .connectFailed)) }
    }

    func testATextMessageAndAnOversizeMessageEndTheTunnelWithTheirCodes() throws {
        let key = InMemoryDeviceKey()
        for (message, expected) in [("text", RelayErrorCode.protocolError), ("oversize", .frameTooLarge)] {
            let handshaker = Handshaker(enrolled: key)
            let server = try RelayLoopbackServer { connection in
                connection.onFrame = { frame, connection in handshaker.handle(frame, connection) }
            }
            self.server = server
            let statuses = try startClient(server, key: key, localPort: 1)
            waitUntil("READY") { statuses.values.contains(.ready(handshaker.limits)) }
            let relay = try XCTUnwrap(server.connections.first)
            if message == "text" {
                relay.sendText("hello")
            } else {
                relay.send(raw: [UInt8](repeating: 0x01, count: RelayTunnelLimits.maxMessage + 1))
            }
            waitUntil("the tunnel to end after a \(message) message") {
                statuses.values.contains { status in
                    if case .waiting = status { return true }
                    return false
                }
            }
            XCTAssertEqual(statuses.values.last, .waiting(delay: 1, after: .localGoaway(expected)), message)
            if message == "text" {
                waitUntil("GOAWAY(\(expected.name))") { relay.frames.last == goaway(expected) }
            } else {
                // URLSession ends the WebSocket task with the message it refuses to reassemble,
                // so this GOAWAY is handed to a transport that is already closed.
                waitUntil("the connection to close") { relay.isClosed }
            }
            client?.stop()
            server.stop()
        }
    }

    // MARK: - Refusals before the tunnel

    private func firstEnd(_ server: RelayLoopbackServer, trustTestRoot: Bool = true) throws -> RelayTunnelClient.Status {
        let statuses = try startClient(server, key: InMemoryDeviceKey(), localPort: 1, trustTestRoot: trustTestRoot)
        waitUntil("the first attempt to end") { statuses.values.count >= 2 }
        client?.stop()
        return statuses.values[1]
    }

    func testACertificateFromAnUnknownAuthorityStartsTheCertificateBackOffAndSendsNothing() throws {
        let server = try RelayLoopbackServer()
        self.server = server
        guard case .certificateBackOff(let detail) = try firstEnd(server, trustTestRoot: false) else {
            return XCTFail("an untrusted certificate must start the certificate back-off")
        }
        XCTAssertFalse(detail.isEmpty)
        XCTAssertEqual(server.offeredSubprotocols.count, 0, "no upgrade was sent")
        XCTAssertTrue(server.connections.allSatisfy { $0.frames.isEmpty }, "no frame was sent")
    }

    func testARelayLimitedToTLS12IsNotUsed() throws {
        let server = try RelayLoopbackServer(maximumTLS: .TLSv12)
        self.server = server
        guard case .waiting(_, after: .transport(.connectFailed)) = try firstEnd(server) else {
            return XCTFail("TLS 1.2 must fail the connection, and is not a certificate failure")
        }
        XCTAssertEqual(server.connections.filter { !$0.frames.isEmpty }.count, 0)
    }

    func testTooManyRequestsBacksOffFromTheLongestDelay() throws {
        let server = try RelayLoopbackServer(behaviour: .status(429))
        self.server = server
        XCTAssertEqual(try firstEnd(server), .waiting(delay: 60, after: .transport(.httpStatus(429))))
    }

    func testAnotherStatusBacksOffFromOneSecond() throws {
        let server = try RelayLoopbackServer(behaviour: .status(503))
        self.server = server
        XCTAssertEqual(try firstEnd(server), .waiting(delay: 1, after: .transport(.httpStatus(503))))
    }

    func testAnUpgradeWithoutTheSubprotocolIsClosed() throws {
        let server = try RelayLoopbackServer(behaviour: .webSocket(subprotocol: nil))
        self.server = server
        XCTAssertEqual(try firstEnd(server), .waiting(delay: 1, after: .transport(.subprotocolMissing)))
        XCTAssertEqual(server.connections.first?.frames, [], "no HELLO is sent on such a connection")
    }

    func testARelayThatAcceptsAndNeverAnswersIsGivenUpAtTheDialDeadline() throws {
        XCTAssertEqual(RelayTunnelLimits.dialTimeout, 10)
        XCTAssertEqual(try RelayWebSocketDialer(trustedCAFile: nil).dialTimeout, RelayTunnelLimits.dialTimeout)
        // TCP is accepted and nothing is ever said: no TLS, no upgrade.
        let silent = try SinkListener(reads: false)
        defer { silent.stop() }
        var dialer = try RelayWebSocketDialer(trustedCAFile: nil)
        dialer.dialTimeout = 0.5
        let events = Collected<RelayTransportEvent>()
        let started = Date()
        let transport = dialer.dial(try RelayEndpoint("https://localhost:\(silent.port)")) { events.add($0) }
        waitUntil("the dial to be given up", timeout: 8) { !events.values.isEmpty }
        guard case .ended(.connectFailed(let detail))? = events.values.first else {
            return XCTFail("a silent relay is a failed connection: \(events.values)")
        }
        XCTAssertTrue(detail.contains("no answer"), detail)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        transport.close()
        XCTAssertEqual(events.values.count, 1, "the end is reported once")
    }

    // MARK: - The local socket when a stream or the tunnel ends

    func testAGracefulCloseWritesEveryQueuedByteThenFinishes() throws {
        let sink = try SinkListener(reads: true)
        defer { sink.stop() }
        let events = Collected<LocalTargetEvent>()
        let connection = LoopbackLocalTarget(port: sink.port).connect(preface: []) { events.add($0) }
        waitUntil("the local connection") { events.values.contains(.connected) }
        let chunk = [UInt8](repeating: 0x5a, count: 1 << 20)
        for _ in 0..<8 { connection.write(chunk) }
        connection.close(graceful: true)
        waitUntil("the sink to see the end of the stream") { sink.isEnded }
        XCTAssertEqual(sink.received, 8 << 20, "bytes handed over before the close are not cut")
    }

    func testAPeerThatStoppedReadingLosesItsBytesAfterTheDrainTime() throws {
        let sink = try SinkListener(reads: false)
        defer { sink.stop() }
        let events = Collected<LocalTargetEvent>()
        let target = LoopbackLocalTarget(port: sink.port, drainTimeout: 0.5)
        let connection = target.connect(preface: []) { events.add($0) }
        waitUntil("the local connection") { events.values.contains(.connected) && sink.hasPeer }
        // Far more than the socket buffers hold, so the close cannot finish while nothing reads.
        let chunk = [UInt8](repeating: 0x5a, count: 1 << 20)
        for _ in 0..<32 { connection.write(chunk) }
        connection.close(graceful: true)
        Thread.sleep(forTimeInterval: 1.5)
        sink.startReading()
        waitUntil("the sink to see the connection dropped") { sink.isEnded }
        XCTAssertLessThan(sink.received, 32 << 20, "the socket was dropped at the drain time, not held open")
        XCTAssertEqual(LoopbackLocalTarget(port: 1).drainTimeout, RelayTunnelLimits.drainTimeout)
        XCTAssertEqual(RelayTunnelLimits.drainTimeout, 30)
    }

    func testALocalConnectionIsAnnouncedBeforeItsHeaderAndForgottenWhenItCloses() throws {
        let sink = try SinkListener(reads: true)
        defer { sink.stop() }
        let relayed = RelayedPeers()
        let events = Collected<LocalTargetEvent>()
        let preface: [UInt8] = [1, 2, 3, 4]
        let connection = LoopbackLocalTarget(port: sink.port, relayed: relayed).connect(preface: preface) {
            events.add($0)
        }
        waitUntil("the header to arrive") { sink.received == preface.count }
        // By the time the listener holds the header, the port it came from is announced.
        XCTAssertEqual(relayed.announcedCount, 1)
        connection.close(graceful: true)
        waitUntil("the source to be forgotten after a graceful close") { relayed.announcedCount == 0 }
        let dropped = LoopbackLocalTarget(port: sink.port, relayed: relayed).connect(preface: preface) {
            events.add($0)
        }
        waitUntil("the second announcement") { relayed.announcedCount == 1 }
        dropped.close(graceful: false)
        waitUntil("the source to be forgotten after a drop") { relayed.announcedCount == 0 }

        // A tunnel that writes no header announces nothing.
        let plain = LoopbackLocalTarget(port: sink.port).connect(preface: []) { events.add($0) }
        waitUntil("the plain connection") { events.values.filter { $0 == .connected }.count == 3 }
        XCTAssertEqual(relayed.announcedCount, 0)
        plain.close(graceful: false)
    }

    func testAbortingAConnectionGivesItsStreamUpInsteadOfEndingIt() throws {
        let sink = try SinkListener(reads: true)
        defer { sink.stop() }
        let relayed = RelayedPeers()
        let events = Collected<LocalTargetEvent>()
        let connection = LoopbackLocalTarget(port: sink.port, relayed: relayed).connect(preface: [1]) { events.add($0) }
        waitUntil("the connection") { sink.peerEndpoint != nil && relayed.announcedCount == 1 }
        connection.read(max: 100)
        let endpoint = try XCTUnwrap(sink.peerEndpoint)
        let abort = try XCTUnwrap(relayed.abort(for: endpoint))
        abort()
        waitUntil("the abort") { events.values.contains(.aborted) }
        XCTAssertFalse(events.values.contains(.failed), "a failure would let what is waiting still be delivered")
        XCTAssertFalse(events.values.contains(.end), "an end would let what is waiting still be delivered")
        waitUntil("the source to be forgotten") { relayed.abort(for: endpoint) == nil }
        events.removeAll()
        abort()
        waitUntil("the abort of one that is over") { events.values == [.aborted] }
    }

    func testAnUnreadableCAFileIsRefused() throws {
        let path = NSTemporaryDirectory() + "relay-ca-\(UUID().uuidString).pem"
        try "not a certificate".write(toFile: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertThrowsError(try RelayWebSocketDialer(trustedCAFile: path)) {
            XCTAssertEqual($0 as? RelayServerTrust.TrustError, .noCertificate(path))
        }
        XCTAssertEqual(try RelayWebSocketDialer(trustedCAFile: nil).extraAnchors.count, 0)
    }
}
