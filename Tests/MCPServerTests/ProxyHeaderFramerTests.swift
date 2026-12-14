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
// ABOUTME: The public listener reads a PROXY v2 header only on a loopback connection the relay tunnel announced.
// ABOUTME: Real sockets and the production TLS listener: a header from anyone else is a refused connection.

import HelperLib
import Network
import os
import XCTest
@testable import mirroir_mcp

final class ProxyHeaderFramerTests: XCTestCase {

    private var stub: HTTPSTestStub?
    private var splices: [PrefaceSplice] = []

    override func tearDown() {
        splices.forEach { $0.stop() }
        splices = []
        stub?.stop()
        stub = nil
    }

    /// A TLS client whose connection reaches `port` behind `preface`, the way a relayed client's does.
    private func client(to port: UInt16, behind preface: [UInt8], announcingTo peers: RelayedPeers?) throws
        -> TLSTestClient {
        let splice = try PrefaceSplice(upstream: port, preface: preface, announcingTo: peers)
        splices.append(splice)
        return try TLSTestClient(port: splice.port)
    }

    private let request = "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"

    private func header(from source: [UInt8] = [203, 0, 113, 7]) -> [UInt8] {
        ProxyProtocolV2.header(for: .init(family: .ipv4, sourceAddress: source, destinationAddress: [198, 51, 100, 10],
                                          sourcePort: 51_234, destinationPort: 443, sni: "phone.example.com"))
    }

    private func start(relayed: RelayedPeers?) throws -> UInt16 {
        let stub = try HTTPSTestStub(relayed: relayed, limits: .none) { _, peer in .text(200, "peer \(peer.host)") }
        self.stub = stub
        return stub.port
    }

    // MARK: - The verdict on the first bytes

    func testTheFirstBytesDecideWhatAConnectionIs() throws {
        let hello: [UInt8] = [0x16, 0x03, 0x01, 0x02, 0x00]
        let header = header()
        XCTAssertEqual(ProxyHeaderFramer.judge([], fromTunnel: false), .needMore)
        XCTAssertEqual(ProxyHeaderFramer.judge(hello, fromTunnel: false), .passThrough)
        XCTAssertEqual(ProxyHeaderFramer.judge(Array(hello.prefix(1)), fromTunnel: false), .passThrough)
        // Anyone else who starts like a header is refused at its first byte.
        XCTAssertEqual(ProxyHeaderFramer.judge(header + hello, fromTunnel: false), .refuse)
        XCTAssertEqual(ProxyHeaderFramer.judge(Array(header.prefix(1)), fromTunnel: false), .refuse)

        // The tunnel's connections must start with a whole, valid header.
        XCTAssertEqual(ProxyHeaderFramer.judge(Array(header.prefix(5)), fromTunnel: true), .needMore)
        XCTAssertEqual(ProxyHeaderFramer.judge(Array(header.dropLast()), fromTunnel: true), .needMore)
        guard case .header(let parsed) = ProxyHeaderFramer.judge(header + hello, fromTunnel: true) else {
            return XCTFail("the tunnel's header was not read")
        }
        XCTAssertEqual(parsed.length, header.count)
        XCTAssertEqual(parsed.addresses?.sourceAddress, [203, 0, 113, 7])
        XCTAssertEqual(ProxyHeaderFramer.judge(hello, fromTunnel: true), .refuse)
        var unsupported = header
        unsupported[13] = 0x12
        XCTAssertEqual(ProxyHeaderFramer.judge(unsupported, fromTunnel: true), .refuse)
    }

    func testOnlyAnAnnouncedLoopbackSourceIsTrustedAndForgottenWithItsConnection() throws {
        let port = try XCTUnwrap(NWEndpoint.Port(rawValue: 50_001))
        func source(_ host: NWEndpoint.Host) -> RelayedPeers.Source? {
            RelayedPeers.Source(.hostPort(host: host, port: port))
        }
        let v4 = try XCTUnwrap(source(.ipv4(.loopback)))
        let v6 = try XCTUnwrap(source(.ipv6(.loopback)))
        XCTAssertEqual(v4.port, 50_001)
        // A dual-stack listener sees an IPv4 peer IPv4-mapped: the same source.
        XCTAssertEqual(source(.ipv6(try XCTUnwrap(IPv6Address("::ffff:127.0.0.1")))), v4)
        XCTAssertNil(source(.ipv4(try XCTUnwrap(IPv4Address("192.0.2.1")))))
        XCTAssertNil(source(.ipv6(try XCTUnwrap(IPv6Address("::ffff:192.0.2.1")))))
        XCTAssertNil(source(.name("localhost", nil)))
        XCTAssertNil(RelayedPeers.Source(nil))

        let peers = RelayedPeers()
        XCTAssertFalse(peers.isAnnounced(v4))
        let reports = OSAllocatedUnfairLock(initialState: 0)
        peers.announce(v4) { reports.withLock { $0 += 1 } }
        XCTAssertTrue(peers.isAnnounced(v4))
        peers.authenticated(v4)
        // A source nobody announced reaches no tunnel.
        peers.authenticated(v6)
        XCTAssertEqual(reports.withLock { $0 }, 1)
        // The same port number on the other loopback family belongs to another program.
        XCTAssertNotEqual(v4, v6)
        XCTAssertFalse(peers.isAnnounced(v6))
        XCTAssertNil(peers.client(behind: v4))
        peers.record(PeerAddress(host: "203.0.113.7"), from: v4)
        XCTAssertEqual(peers.client(behind: v4)?.host, "203.0.113.7")
        XCTAssertNil(peers.client(behind: v6))
        peers.forget(v4)
        XCTAssertFalse(peers.isAnnounced(v4))
        peers.authenticated(v4)
        XCTAssertEqual(reports.withLock { $0 }, 1, "a forgotten connection's port may be another program's")
        XCTAssertNil(peers.client(behind: v4), "the port may belong to another program next")
    }

    func testAHeadersSourceAddressIsNamedLikeAnyPeer() throws {
        func addresses(_ family: RelayTunnelFrame.AddressFamily, _ source: [UInt8]) -> ProxyProtocolV2.Addresses {
            .init(family: family, sourceAddress: source, destinationAddress: source, sourcePort: 1, destinationPort: 2)
        }
        XCTAssertEqual(RelayedPeers.peer(of: addresses(.ipv4, [203, 0, 113, 7]))?.host, "203.0.113.7")
        var v6 = [UInt8](repeating: 0, count: 16)
        v6[0] = 0x20; v6[1] = 0x01; v6[2] = 0x0d; v6[3] = 0xb8; v6[15] = 1
        XCTAssertEqual(RelayedPeers.peer(of: addresses(.ipv6, v6))?.host, "2001:db8::1")
        let mapped = [UInt8](repeating: 0, count: 10) + [0xff, 0xff, 203, 0, 113, 7]
        XCTAssertEqual(RelayedPeers.peer(of: addresses(.ipv6, mapped))?.host, "203.0.113.7")
        XCTAssertNil(RelayedPeers.peer(of: addresses(.ipv4, [1, 2, 3])))
    }

    // MARK: - The listener

    func testATunnelConnectionIsNamedByItsHeaderAndADirectOneByItsSocket() throws {
        let peers = RelayedPeers()
        let port = try start(relayed: peers)

        // The tunnel's own local connection: it announces its port, writes the header, then carries the client's TLS.
        let relayed = try client(to: port, behind: header(), announcingTo: peers)
        relayed.send(request)
        let reply = relayed.readUntilClosed()
        XCTAssertTrue(reply.hasPrefix("HTTP/1.1 200 "), reply)
        XCTAssertTrue(reply.hasSuffix("peer 203.0.113.7\n"), reply)

        // A client that reaches the listener directly is named by its own address, as without a relay.
        let direct = try TLSTestClient(port: port)
        direct.send(request)
        XCTAssertTrue(direct.readUntilClosed().hasSuffix("peer 127.0.0.1\n"))
    }

    func testAHeaderFromAnyoneElseIsARefusedConnection() throws {
        let peers = RelayedPeers()
        let port = try start(relayed: peers)

        // Loopback, but not a connection the tunnel announced: another program on this Mac forging an address.
        XCTAssertThrowsError(try client(to: port, behind: header(from: [198, 51, 100, 99]), announcingTo: nil),
                             "TLS must not start behind a header nobody announced")
        let raw = try SocketClient(port: port, timeoutSeconds: 5)
        raw.send(header(from: [198, 51, 100, 99]))
        let started = Date()
        XCTAssertThrowsError(try raw.read(1), "the connection is closed without a byte")
        XCTAssertLessThan(Date().timeIntervalSince(started), 4, "closed by the listener, not by the read timeout")

        // The listener still serves, and still names nobody by a header it refused.
        let direct = try TLSTestClient(port: port)
        direct.send(request)
        XCTAssertTrue(direct.readUntilClosed().hasSuffix("peer 127.0.0.1\n"))
    }

    func testTheSamePortOnTheOtherLoopbackFamilyIsNotTheTunnel() throws {
        let peers = RelayedPeers()
        let port = try start(relayed: peers)

        // Another program binds the tunnel's port number on IPv6 loopback, where ports are its own.
        let descriptor = socket(AF_INET6, SOCK_STREAM, 0)
        defer { Darwin.close(descriptor) }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var local = sockaddr_in6()
        local.sin6_family = sa_family_t(AF_INET6)
        local.sin6_addr = in6addr_loopback
        var length = socklen_t(MemoryLayout<sockaddr_in6>.size)
        XCTAssertEqual(withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, length) }
        }, 0)
        XCTAssertEqual(withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.getsockname(descriptor, $0, &length) }
        }, 0)
        let sourcePort = try XCTUnwrap(NWEndpoint.Port(rawValue: UInt16(bigEndian: local.sin6_port)))
        // The tunnel announced that port number, from IPv4 loopback.
        peers.announce(try XCTUnwrap(RelayedPeers.Source(.hostPort(host: .ipv4(.loopback), port: sourcePort)))) {}

        var remote = sockaddr_in6()
        remote.sin6_family = sa_family_t(AF_INET6)
        remote.sin6_addr = in6addr_loopback
        remote.sin6_port = port.bigEndian
        XCTAssertEqual(withUnsafePointer(to: &remote) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }, 0, "the public listener is reachable on IPv6 loopback")
        let forged = header(from: [198, 51, 100, 99])
        XCTAssertEqual(forged.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }, forged.count)
        var byte: UInt8 = 0
        let started = Date()
        XCTAssertLessThanOrEqual(Darwin.read(descriptor, &byte, 1), 0, "the connection is closed without a byte")
        XCTAssertLessThan(Date().timeIntervalSince(started), 4, "refused at once, not left to the read timeout")
    }

    func testARequestBodyLargerThanOneDeliveryArrivesWholeBehindTheHeader() throws {
        let peers = RelayedPeers()
        let stub = try HTTPSTestStub(relayed: peers, limits: .none) { request, peer in
            let sum = request.body.reduce(UInt32(0)) { $0 &+ UInt32($1) }
            return .text(200, "\(request.body.count) bytes, sum \(sum), peer \(peer.host)")
        }
        self.stub = stub
        // Several times the most the framer hands to TLS in one step.
        let body = (0..<300_000).map { UInt8(0x20 + ($0 &* 31) % 0x5f) }
        let sum = body.reduce(UInt32(0)) { $0 &+ UInt32($1) }
        let relayed = try client(to: stub.port, behind: header(), announcingTo: peers)
        relayed.send("POST /upload HTTP/1.1\r\nHost: localhost\r\nContent-Length: \(body.count)\r\n\r\n")
        relayed.send(String(decoding: body, as: UTF8.self))
        let reply = relayed.readUntilClosed()
        XCTAssertTrue(reply.hasSuffix("\(body.count) bytes, sum \(sum), peer 203.0.113.7\n"), String(reply.suffix(80)))
    }

    func testATunnelConnectionWithoutItsHeaderIsRefused() throws {
        let peers = RelayedPeers()
        let port = try start(relayed: peers)
        XCTAssertThrowsError(try client(to: port, behind: [], announcingTo: peers),
                             "an announced connection must start with its header")
    }

    func testAListenerWithoutARelayReadsNoHeaderAtAll() throws {
        let port = try start(relayed: nil)
        XCTAssertThrowsError(try client(to: port, behind: header(), announcingTo: nil))
        let direct = try TLSTestClient(port: port)
        direct.send(request)
        XCTAssertTrue(direct.readUntilClosed().hasSuffix("peer 127.0.0.1\n"))
    }

    // MARK: - Handshake and idle limits

    func testAConnectionThatNeverFinishesItsHandshakeIsClosed() throws {
        let stub = try HTTPSTestStub(relayed: nil, limits: .init(establish: 0.4, idle: nil)) { _, _ in .text(200, "ok") }
        self.stub = stub
        let silent = try SocketClient(port: stub.port, timeoutSeconds: 5)
        let started = Date()
        XCTAssertThrowsError(try silent.read(1))
        let waited = Date().timeIntervalSince(started)
        XCTAssertGreaterThan(waited, 0.3)
        XCTAssertLessThan(waited, 4, "closed at the handshake limit, long before the read deadline")

        // A client that does shake hands within the limit is served, however long after the limit it asks.
        let client = try TLSTestClient(port: stub.port)
        Thread.sleep(forTimeInterval: 0.8)
        client.send(request)
        XCTAssertTrue(client.readUntilClosed().hasPrefix("HTTP/1.1 200 "))
    }

    func testAConnectionThatGoesSilentBeforeItsRequestIsWholeIsClosed() throws {
        let stub = try HTTPSTestStub(relayed: nil, limits: .init(establish: nil, idle: 0.5)) { _, _ in .text(200, "ok") }
        self.stub = stub
        let never = try TLSTestClient(port: stub.port)
        var started = Date()
        XCTAssertEqual(never.readUntilClosed(), "", "no request, no answer")
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)

        let half = try TLSTestClient(port: stub.port)
        half.send("GET / HTTP/1.1\r\n")
        started = Date()
        XCTAssertEqual(half.readUntilClosed(), "")
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)

        // Bytes that keep arriving are not silence, even when the whole request takes longer than the limit.
        let slow = try TLSTestClient(port: stub.port)
        for piece in ["GET / HT", "TP/1.1\r\n", "Host: loc", "alhost\r\n", "\r\n"] {
            slow.send(piece)
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTAssertTrue(slow.readUntilClosed().hasPrefix("HTTP/1.1 200 "))
    }

    func testAnAnswerThatTakesLongerThanTheIdleLimitIsStillDelivered() throws {
        let stub = try HTTPSTestStub(relayed: nil, limits: .init(establish: 0.3, idle: 0.3)) { _, _ in
            Thread.sleep(forTimeInterval: 1.2)
            return .text(200, "late but whole")
        }
        self.stub = stub
        let client = try TLSTestClient(port: stub.port)
        client.send(request)
        XCTAssertTrue(client.readUntilClosed().hasSuffix("late but whole\n"))
    }

    func testAnUpgradedConnectionIsNotHeldToTheIdleLimit() throws {
        let stub = try HTTPSTestStub(
            relayed: nil, limits: .init(establish: 0.3, idle: 0.3),
            upgrade: { _, _ in
                .accepted { connection, _, queue in
                    // The new owner speaks long after the idle limit, then closes.
                    queue.asyncAfter(deadline: .now() + 1.2) {
                        connection.send(content: Data("owned".utf8), completion: .contentProcessed { _ in
                            connection.cancel()
                        })
                    }
                }
            },
            respond: { _, _ in .text(200, "not upgraded") })
        self.stub = stub
        let client = try TLSTestClient(port: stub.port)
        client.send(request)
        XCTAssertEqual(client.readUntilClosed(), "owned")
    }

    func testARelayedClientHoldsTheShareOfTheAddressItsHeaderStates() throws {
        let peers = RelayedPeers()
        let stub = try HTTPSTestStub(
            relayed: peers, limits: .init(establish: nil, idle: nil, maxConnections: 16, maxPerAddress: 2)
        ) { _, peer in .text(200, "peer \(peer.host)") }
        self.stub = stub

        // Two clients behind the relay at one address: every one of them reaches the listener from loopback.
        let held = try (0..<2).map { _ in try client(to: stub.port, behind: header(), announcingTo: peers) }
        held.forEach { $0.send("GET / HTTP/1.1\r\n") }
        Thread.sleep(forTimeInterval: 0.3)

        let third = try? client(to: stub.port, behind: header(), announcingTo: peers)
        third?.send(request)
        XCTAssertEqual(third?.readUntilClosed() ?? "", "", "the address holds its share: closed without an answer")

        let other = try client(to: stub.port, behind: header(from: [198, 51, 100, 9]), announcingTo: peers)
        other.send(request)
        XCTAssertTrue(other.readUntilClosed().hasSuffix("peer 198.51.100.9\n"), "another relayed address is served")

        let direct = try TLSTestClient(port: stub.port)
        direct.send(request)
        XCTAssertTrue(direct.readUntilClosed().hasSuffix("peer 127.0.0.1\n"), "and so is a client that is not relayed")

        held[0].close()
        var reply = ""
        let end = Date().addingTimeInterval(3)
        repeat {
            let again = try client(to: stub.port, behind: header(), announcingTo: peers)
            again.send(request)
            reply = again.readUntilClosed()
            if reply.isEmpty { usleep(50_000) }
        } while reply.isEmpty && Date() < end
        XCTAssertTrue(reply.hasSuffix("peer 203.0.113.7\n"), "a closed connection gives its place back: \(reply)")
    }

    func testSilentConnectionsPastTheTotalAreClosedAtTheHandshakeLimitToo() throws {
        let stub = try HTTPSTestStub(
            relayed: nil, limits: .init(establish: 0.4, idle: nil, maxConnections: 2, maxPerAddress: nil)
        ) { _, _ in .text(200, "ok") }
        self.stub = stub
        // Five connections that never say a word: two hold the places, three are past the total.
        let silent = try (0..<5).map { _ in try SocketClient(port: stub.port, timeoutSeconds: 5) }
        Thread.sleep(forTimeInterval: 1.2)
        let client = try TLSTestClient(port: stub.port)
        client.send(request)
        XCTAssertTrue(client.readUntilClosed().hasPrefix("HTTP/1.1 200 "),
                      "a refused connection that never shakes hands does not keep a place")
        XCTAssertEqual(silent.count, 5)
    }

    func testThePublicLimitsHaveSettingsAndDefaults() {
        XCTAssertEqual(TimingConstants.servePublicHandshakeTimeoutSeconds, 10)
        XCTAssertEqual(TimingConstants.servePublicIdleTimeoutSeconds, 15)
        XCTAssertEqual(TimingConstants.servePublicMaxConnections, 64)
        XCTAssertEqual(TimingConstants.servePublicMaxConnectionsPerAddress, 8)
        XCTAssertEqual(EnvConfig.servePublicHandshakeTimeoutSeconds, 10)
        XCTAssertEqual(EnvConfig.servePublicIdleTimeoutSeconds, 15)
        XCTAssertEqual(EnvConfig.servePublicMaxConnections, 64)
        XCTAssertEqual(EnvConfig.servePublicMaxConnectionsPerAddress, 8)
        XCTAssertEqual(NetworkHTTPServer.ConnectionLimits.none,
                       .init(establish: nil, idle: nil, maxConnections: NetworkHTTPServer.maxConnections,
                             maxPerAddress: nil))
    }
}
