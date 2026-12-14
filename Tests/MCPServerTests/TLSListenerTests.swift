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
// ABOUTME: Tests the public TLS listener: what a certificate covers and when it expires, the wildcard bind, the peer
// ABOUTME: address, and swapping the identity of a running listener while a connection it already accepted finishes.

import Network
import XCTest
@testable import mirroir_mcp

final class TLSListenerTests: XCTestCase {

    private var fixtures: [TLSTestCertificates] = []
    private var server: NetworkHTTPServer?

    override func tearDown() {
        server?.stop()
        server = nil
        fixtures.forEach { $0.remove() }
        fixtures = []
    }

    private func chain(_ subjectAltName: String = "DNS:localhost,IP:127.0.0.1") throws -> TLSTestCertificates {
        let files = try TLSTestCertificates()
        fixtures.append(files)
        try files.makeChain(subjectAltName: subjectAltName)
        return files
    }

    private func identity(_ files: TLSTestCertificates) throws -> TLSIdentity {
        try TLSIdentityLoader.load(certificatePath: files.path("fullchain.pem"), keyPath: files.path("leaf.key"))
    }

    // MARK: - Certificate facts

    func testTheLeafCoversItsNamesAndNoOther() throws {
        let leaf = try identity(try chain()).leaf
        XCTAssertTrue(TLSListener.covers(leaf, host: "localhost"))
        XCTAssertTrue(TLSListener.covers(leaf, host: "LOCALHOST"))
        XCTAssertTrue(TLSListener.covers(leaf, host: "127.0.0.1"))
        XCTAssertFalse(TLSListener.covers(leaf, host: "phone.example.com"))
        XCTAssertFalse(TLSListener.covers(leaf, host: "127.0.0.2"))
    }

    func testAWildcardCoversOneLabelOnly() throws {
        let leaf = try identity(try chain("DNS:*.example.com")).leaf
        XCTAssertTrue(TLSListener.covers(leaf, host: "phone.example.com"))
        XCTAssertFalse(TLSListener.covers(leaf, host: "example.com"))
        XCTAssertFalse(TLSListener.covers(leaf, host: "a.phone.example.com"))
        XCTAssertFalse(TLSListener.covers(leaf, host: "phone.example.org"))
    }

    func testTheExpiryIsReadAndWarnedAboutInTime() throws {
        let leaf = try identity(try chain()).leaf
        let expiry = try XCTUnwrap(TLSListener.notAfter(leaf))
        let days = Double(TLSTestCertificates.validityDays) ?? 0
        XCTAssertEqual(expiry.timeIntervalSinceNow, days * 86_400, accuracy: 3_600)
        XCTAssertEqual(TLSListener.daysLeftIfExpiringSoon(leaf, now: Date()), 1)
        XCTAssertNil(TLSListener.daysLeftIfExpiringSoon(leaf, now: expiry.addingTimeInterval(-30 * 86_400)))
    }

    func testOnlyAServableIdentityLoads() throws {
        let files = try chain()
        let cert = files.path("fullchain.pem")
        let key = files.path("leaf.key")
        XCTAssertNoThrow(try TLSListener.loadServable(certificatePath: cert, keyPath: key, host: "localhost"))
        XCTAssertThrowsError(try TLSListener.loadServable(certificatePath: cert, keyPath: key,
                                                          host: "phone.example.com")) {
            XCTAssertEqual($0 as? TLSListener.ServeError, .doesNotCover(host: "phone.example.com"))
        }
        let later = Date().addingTimeInterval(30 * 86_400)
        XCTAssertThrowsError(try TLSListener.loadServable(certificatePath: cert, keyPath: key, host: "localhost",
                                                          now: later)) {
            guard case .expired = $0 as? TLSListener.ServeError else { return XCTFail("\($0)") }
        }
        let absent = files.path("absent.key")
        XCTAssertThrowsError(try TLSListener.loadServable(certificatePath: cert, keyPath: absent, host: "localhost")) {
            XCTAssertEqual($0 as? TLSIdentityLoader.LoadError, .missingKey(absent))
            XCTAssertFalse($0.localizedDescription.contains("install-agent"))
        }
    }

    // MARK: - The listener

    /// A public listener on an ephemeral port that answers every request
    /// with the peer address it saw.
    private func startPublic(_ identity: TLSIdentity) throws -> UInt16 {
        let listener = NetworkHTTPServer(mode: .publicTLS(port: 0, identity: identity)) { _ in }
        try listener.start(responder: HTTPResponder(
            refuse: { _, _ in nil },
            respond: { _, channel in .whole(.text(200, "peer \(channel.peer.host)")) }))
        server = listener
        return try XCTUnwrap(listener.boundPort)
    }

    func testThePublicListenerBindsEveryInterfaceAndNamesAnIPv4PeerPlainly() throws {
        let port = try startPublic(try identity(try chain()))
        let client = try TLSTestClient(port: port)
        client.send("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n")
        let reply = client.readUntilClosed()
        XCTAssertTrue(reply.hasPrefix("HTTP/1.1 200 "), reply)
        XCTAssertTrue(reply.hasSuffix("peer 127.0.0.1\n"), reply)

        let v6 = try TLSTestClient(port: port, host: "::1")
        v6.send("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n")
        XCTAssertTrue(v6.readUntilClosed().hasSuffix("peer ::1\n"))
    }

    func testAPlainTextRequestGetsNoAnswer() throws {
        let port = try startPublic(try identity(try chain()))
        let client = try SocketClient(port: port)
        client.send("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n")
        XCTAssertFalse((try? client.responseHead())?.hasPrefix("HTTP/1.1 200") ?? false)
    }

    func testASwappedIdentityIsServedAndAnAcceptedConnectionFinishes() throws {
        let first = try identity(try chain())
        let second = try identity(try chain())
        let port = try startPublic(first)
        let listener = try XCTUnwrap(server)

        let inFlight = try TLSTestClient(port: port)
        inFlight.send("GET / HTTP/1.1\r\n")
        XCTAssertEqual(inFlight.leaf.map(SecCertificateCopyData), SecCertificateCopyData(first.leaf))

        try listener.replaceIdentity(second)
        XCTAssertEqual(listener.boundPort, port, "the same port is bound again")

        inFlight.send("Host: localhost\r\n\r\n")
        XCTAssertTrue(inFlight.readUntilClosed().hasPrefix("HTTP/1.1 200 "), "a connection accepted before the swap is served")

        let fresh = try TLSTestClient(port: port)
        XCTAssertEqual(fresh.leaf.map(SecCertificateCopyData), SecCertificateCopyData(second.leaf))
        fresh.send("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n")
        XCTAssertTrue(fresh.readUntilClosed().hasPrefix("HTTP/1.1 200 "))
    }

    func testNothingServesAfterStopEvenWhenASwapRunsAtTheSameTime() throws {
        let first = try identity(try chain())
        let second = try identity(try chain())
        for _ in 0..<5 {
            let listener = NetworkHTTPServer(mode: .publicTLS(port: 0, identity: first)) { _ in }
            try listener.start(responder: HTTPResponder(refuse: { _, _ in nil },
                                                         respond: { _, _ in .whole(.text(200, "ok")) }))
            let swapped = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                _ = try? listener.replaceIdentity(second)
                swapped.signal()
            }
            listener.stop()
            XCTAssertEqual(swapped.wait(timeout: .now() + 10), .success)
            XCTAssertNil(listener.boundPort, "a swap racing stop never leaves a listener serving")
        }
        let stopped = NetworkHTTPServer(mode: .publicTLS(port: 0, identity: first)) { _ in }
        try stopped.start(responder: HTTPResponder(refuse: { _, _ in nil },
                                                         respond: { _, _ in .whole(.text(200, "ok")) }))
        stopped.stop()
        XCTAssertThrowsError(try stopped.replaceIdentity(second)) {
            XCTAssertEqual($0 as? NetworkHTTPServer.IdentitySwapError, .notRunning)
        }
    }

    func testOnlyARunningPublicListenerSwapsItsIdentity() throws {
        let identity = try identity(try chain())
        let loopback = NetworkHTTPServer(mode: .loopback(port: 0)) { _ in }
        XCTAssertThrowsError(try loopback.replaceIdentity(identity)) {
            XCTAssertEqual($0 as? NetworkHTTPServer.IdentitySwapError, .notPublic)
        }
        let idle = NetworkHTTPServer(mode: .publicTLS(port: 0, identity: identity)) { _ in }
        XCTAssertThrowsError(try idle.replaceIdentity(identity)) {
            XCTAssertEqual($0 as? NetworkHTTPServer.IdentitySwapError, .notRunning)
        }
    }

    func testAPeerAddressIsNamedWithoutPortOrScope() throws {
        let v4 = NWEndpoint.hostPort(host: .ipv4(try XCTUnwrap(IPv4Address("203.0.113.7"))), port: 443)
        XCTAssertEqual(NetworkHTTPServer.peer(of: v4).host, "203.0.113.7")
        let mapped = NWEndpoint.hostPort(host: .ipv6(try XCTUnwrap(IPv6Address("::ffff:203.0.113.7"))), port: 443)
        XCTAssertEqual(NetworkHTTPServer.peer(of: mapped).host, "203.0.113.7")
        let v6 = NWEndpoint.hostPort(host: .ipv6(try XCTUnwrap(IPv6Address("2001:db8::1"))), port: 443)
        XCTAssertEqual(NetworkHTTPServer.peer(of: v6).host, "2001:db8::1")
    }
}
