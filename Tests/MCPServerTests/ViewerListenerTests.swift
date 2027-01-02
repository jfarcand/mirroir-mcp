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
// ABOUTME: Tests for the viewer's two real listeners over TCP: loopback-only binds, the VNC password, and the WebSocket gate.
// ABOUTME: A raw socket client speaks RFB and HTTP byte for byte, the way Screen Sharing and a browser would.

import Darwin
import os
import XCTest
import HelperLib
@testable import mirroir_mcp

/// A blocking TCP client with a read timeout.
final class SocketClient {
    private let descriptor: Int32

    init(port: UInt16, timeoutSeconds: Int = 5) throws {
        descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var timeout = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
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
    }

    deinit { close(descriptor) }

    func send(_ bytes: [UInt8]) {
        _ = bytes.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
    }

    func send(_ text: String) { send(Array(text.utf8)) }

    /// Exactly `count` bytes, or a throw when the peer closes or times out first.
    func read(_ count: Int) throws -> [UInt8] {
        var out: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: max(count, 1))
        while out.count < count {
            let got = chunk.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, count - out.count) }
            guard got > 0 else { throw RFBTestError.truncated("got \(out.count) of \(count)") }
            out.append(contentsOf: chunk.prefix(got))
        }
        return out
    }

    func u32() throws -> Int {
        let bytes = try read(4)
        return Int(bytes[0]) << 24 | Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
    }

    /// The HTTP response head, through the blank line.
    func responseHead() throws -> String {
        var head: [UInt8] = []
        while !head.suffix(4).elementsEqual(Array("\r\n\r\n".utf8)) {
            head.append(contentsOf: try read(1))
        }
        return String(decoding: head, as: UTF8.self)
    }

    /// Whether the peer said goodbye with a WebSocket close frame, then closed.
    func isWebSocketEnded() -> Bool {
        guard let first = try? read(2), first[0] == 0x88, (try? read(Int(first[1]))) != nil else { return false }
        return isClosedByPeer()
    }

    /// Whether the peer closed: a read returns end of file.
    func isClosedByPeer() -> Bool {
        var byte: UInt8 = 0
        return Darwin.read(descriptor, &byte, 1) == 0
    }
}

final class ViewerListenerTests: XCTestCase {

    private let token = String(repeating: "ef", count: 32)
    private var stream: FedFrameStream!
    private var hub: ViewerHub!
    private var vnc: RFBTCPListener?
    private var http: NetworkHTTPServer?

    override func setUp() {
        super.setUp()
        stream = FedFrameStream()
        hub = ViewerFixtures.hub(stream: stream, caller: RecordingToolCaller())
    }

    override func tearDown() {
        vnc?.stop()
        http?.stop()
        super.tearDown()
    }

    private func startVNC(throttle: AuthThrottle = AuthThrottle(baseDelay: 0.01, maxDelay: 0.02))
        throws -> UInt16 {
        let listener = RFBTCPListener(port: 0, password: ViewerFixtures.password, hub: hub, throttle: throttle) { _ in }
        try listener.start()
        vnc = listener
        return try XCTUnwrap(listener.boundPort)
    }

    private func startHTTP(assets: [String: ViewerAsset] = [:], allowedOrigins: Set<String> = [],
                           readTimeout: TimeInterval = NetworkHTTPServer.readTimeout) throws -> UInt16 {
        let server = try ViewerService.startHTTP(
            port: 0, access: ViewerFixtures.access(admitting: token), allowedOrigins: allowedOrigins, hub: hub,
            assets: assets, readTimeout: readTimeout) { _ in }
        http = server
        return try XCTUnwrap(server.boundPort)
    }

    func testBothListenersAnswerOnLoopbackOnly() throws {
        for port in [try startVNC(), try startHTTP()] {
            XCTAssertTrue(LoopbackProbe.canConnect(host: "127.0.0.1", port: port))
            for address in LoopbackProbe.nonLoopbackIPv4Addresses() {
                XCTAssertFalse(LoopbackProbe.canConnect(host: address, port: port), "reachable on \(address)")
            }
        }
    }

    // MARK: - VNC

    /// Run a 3.8 VNC Authentication exchange with `password`; returns the SecurityResult.
    private func authenticate(_ client: SocketClient, password: String) throws -> Int {
        XCTAssertEqual(try client.read(12), Array("RFB 003.008\n".utf8))
        client.send("RFB 003.008\n")
        XCTAssertEqual(try client.read(2), [1, 2], "VNC Authentication is the only type offered")
        client.send([2])
        let challenge = try client.read(16)
        client.send(try RFBVNCAuth.response(challenge: challenge, password: password))
        return try client.u32()
    }

    func testTheRightPasswordReachesServerInit() throws {
        let port = try startVNC()
        let frame = try ViewerFixtures.frame(width: 40, height: 80, sequence: 1)
        DispatchQueue.global().async { [stream] in
            _ = waitUntil { stream?.subscriberCount == 1 }
            stream?.publish(frame)
        }
        let client = try SocketClient(port: port)
        XCTAssertEqual(try authenticate(client, password: ViewerFixtures.password), 0)
        client.send([1])
        let size = try client.read(4)
        XCTAssertEqual(size, [0, 40, 0, 80])
    }

    func testAWrongPasswordIsRefusedWithAReasonAndClosed() throws {
        let port = try startVNC()
        let client = try SocketClient(port: port)
        XCTAssertEqual(try authenticate(client, password: "guessing"), 1)
        let reason = String(decoding: try client.read(try client.u32()), as: UTF8.self)
        XCTAssertEqual(reason, "authentication failed")
        XCTAssertTrue(client.isClosedByPeer())
        XCTAssertEqual(stream.subscriberCount, 0)
    }

    func testTheLockoutRefusesTheNextConnectionBeforeAnyChallenge() throws {
        let port = try startVNC(throttle: AuthThrottle(baseDelay: 0.001, maxDelay: 0.001,
                                                             lockoutThreshold: 1, lockoutSeconds: 60))
        let first = try SocketClient(port: port)
        XCTAssertEqual(try authenticate(first, password: "guessing"), 1)
        let next = try SocketClient(port: port)
        _ = try next.read(12)
        next.send("RFB 003.008\n")
        XCTAssertEqual(try next.read(1), [0], "zero security types: refused")
        let reason = String(decoding: try next.read(try next.u32()), as: UTF8.self)
        XCTAssertTrue(reason.contains("too many wrong passwords"), reason)
    }

    // MARK: - HTTP and WebSocket

    private func upgradeRequest(port: UInt16, host: String? = nil, origin: String? = nil, token: String? = nil) -> String {
        let host = host ?? "127.0.0.1:\(port)"
        return "GET /rfb HTTP/1.1\r\nHost: \(host)\r\nOrigin: \(origin ?? "http://\(host)")\r\n"
            + "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\n"
            + "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
            + "Sec-WebSocket-Protocol: mirroir.rfb, mirroir.token.\(token ?? self.token)\r\n\r\n"
    }

    func testTheWebSocketGateRefusesAWrongTokenHostOrOrigin() throws {
        let port = try startHTTP()
        let cases: [(String, String)] = [
            (upgradeRequest(port: port, token: String(repeating: "00", count: 32)), "401"),
            (upgradeRequest(port: port, host: "attacker.example:\(port)"), "403"),
            (upgradeRequest(port: port, origin: "http://attacker.example"), "403"),
        ]
        for (request, status) in cases {
            let client = try SocketClient(port: port)
            client.send(request)
            let head = try client.responseHead()
            XCTAssertTrue(head.hasPrefix("HTTP/1.1 \(status) "), head)
            XCTAssertFalse(head.contains(token))
        }
        XCTAssertEqual(stream.subscriberCount, 0)
    }

    func testAnUpgradeWithTheTokenSpeaksRFBInBinaryFrames() throws {
        let port = try startHTTP()
        let client = try SocketClient(port: port)
        client.send(upgradeRequest(port: port))
        let head = try client.responseHead()
        XCTAssertTrue(head.hasPrefix("HTTP/1.1 101 Switching Protocols\r\n"), head)
        XCTAssertTrue(head.contains("Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n"), head)
        XCTAssertFalse(head.contains(token), "the token is never echoed")
        XCTAssertEqual(try client.read(2), [0x82, 12], "an unmasked binary frame")
        XCTAssertEqual(try client.read(12), Array("RFB 003.008\n".utf8))
    }

    func testSignOutClosesEveryPageOfThatBrowserAndNoOther() throws {
        let tokens = [token, String(repeating: "ab", count: 32)]
        let given = OSAllocatedUnfairLock(initialState: tokens)
        let access = ViewerAccess(serveToken: ViewerFixtures.serveToken, asking: SilentViewerAsker(),
                                  lockPath: { NSTemporaryDirectory() + "viewer-\(UUID().uuidString).lock" },
                                  makeToken: { given.withLock { $0.removeFirst() } })
        for _ in tokens { _ = access.redeem(ViewerLink.code(serveToken: ViewerFixtures.serveToken)) }
        let server = try ViewerService.startHTTP(port: 0, access: access, allowedOrigins: [], hub: hub,
                                                 assets: [:]) { _ in }
        http = server
        let port = try XCTUnwrap(server.boundPort)
        func open(_ token: String, timeoutSeconds: Int) throws -> SocketClient {
            let page = try SocketClient(port: port, timeoutSeconds: timeoutSeconds)
            page.send(upgradeRequest(port: port, token: token))
            XCTAssertTrue(try page.responseHead().hasPrefix("HTTP/1.1 101 "))
            _ = try page.read(14)
            return page
        }
        let pages = [try open(tokens[0], timeoutSeconds: 5), try open(tokens[0], timeoutSeconds: 5)]
        let otherBrowser = try open(tokens[1], timeoutSeconds: 1)

        let signOut = try SocketClient(port: port)
        signOut.send("DELETE /connect HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n"
            + "Authorization: Bearer \(tokens[0])\r\n\r\n")
        XCTAssertTrue(try signOut.responseHead().hasPrefix("HTTP/1.1 200 "))
        for page in pages { XCTAssertTrue(page.isWebSocketEnded(), "a page of that browser still watches") }
        XCTAssertFalse(otherBrowser.isWebSocketEnded(), "another browser was not signed out")
    }

    func testThePageIsServedAndOtherPathsAreNotFound() throws {
        let port = try startHTTP(assets: ["/": ViewerAsset(contentType: "text/html; charset=utf-8",
                                                          bytes: Array("<p>viewer</p>".utf8))])
        let page = try SocketClient(port: port)
        page.send("GET / HTTP/1.1\r\nHost: localhost:\(port)\r\n\r\n")
        let head = try page.responseHead()
        XCTAssertTrue(head.hasPrefix("HTTP/1.1 200 "), head)
        XCTAssertEqual(try page.read(13), Array("<p>viewer</p>".utf8))

        let missing = try SocketClient(port: port)
        missing.send("GET /other HTTP/1.1\r\nHost: localhost:\(port)\r\n\r\n")
        XCTAssertTrue(try missing.responseHead().hasPrefix("HTTP/1.1 404 "))
    }

    func testAnAllowedOriginOpensTheSocketThroughItsProxyHost() throws {
        let port = try startHTTP(allowedOrigins: ["https://phone.tailnet.ts.net"])
        let client = try SocketClient(port: port)
        client.send(upgradeRequest(port: port, host: "phone.tailnet.ts.net", origin: "https://phone.tailnet.ts.net"))
        let head = try client.responseHead()
        XCTAssertTrue(head.hasPrefix("HTTP/1.1 101 Switching Protocols\r\n"), head)
        XCTAssertEqual(try client.read(2), [0x82, 12])
    }

    /// A token that the owner never let in is refused before any
    /// session starts, and the refusal never echoes what the client sent.
    func testANonMatchingTokenIsRefusedAndNeverEchoed() throws {
        let port = try startHTTP()
        let client = try SocketClient(port: port)
        client.send(upgradeRequest(port: port, token: "mat_Zm9vYmFyYmF6cXV4LWJhc2U2NHVybF90b2tlbg"))
        let head = try client.responseHead()
        XCTAssertTrue(head.hasPrefix("HTTP/1.1 401 "), head)
        XCTAssertFalse(head.contains("mat_Zm9v"), "the token is never echoed")
        XCTAssertEqual(stream.subscriberCount, 0)
    }

    func testAMethodOtherThanGETIsRefusedOnEveryPath() throws {
        let port = try startHTTP(assets: ["/": ViewerAsset(contentType: "text/html; charset=utf-8",
                                                          bytes: Array("<p>viewer</p>".utf8))])
        let page = try SocketClient(port: port)
        page.send("POST / HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nContent-Length: 0\r\n\r\n")
        let pageHead = try page.responseHead()
        XCTAssertTrue(pageHead.hasPrefix("HTTP/1.1 405 "), pageHead)
        XCTAssertTrue(pageHead.contains("Allow: GET\r\n"), pageHead)

        let socket = try SocketClient(port: port)
        // The parser asks any POST for its length (411) before a route sees it.
        socket.send(upgradeRequest(port: port).replacingOccurrences(
            of: "GET /rfb HTTP/1.1\r\n", with: "POST /rfb HTTP/1.1\r\nContent-Length: 0\r\n"))
        let socketHead = try socket.responseHead()
        XCTAssertTrue(socketHead.hasPrefix("HTTP/1.1 405 "), socketHead)
        XCTAssertEqual(stream.subscriberCount, 0)
    }

    /// The read deadline bounds the request only: an upgraded session keeps
    /// talking after it has passed.
    func testAnUpgradedSessionOutlivesTheReadDeadline() throws {
        let port = try startHTTP(readTimeout: 0.2)
        let client = try SocketClient(port: port)
        client.send(upgradeRequest(port: port))
        XCTAssertTrue(try client.responseHead().hasPrefix("HTTP/1.1 101 "))
        XCTAssertEqual(try client.read(2), [0x82, 12])
        XCTAssertEqual(try client.read(12), Array("RFB 003.008\n".utf8))
        Thread.sleep(forTimeInterval: 0.5)
        client.send(Self.maskedBinaryFrame(Array("RFB 003.008\n".utf8)))
        XCTAssertEqual(try client.read(2), [0x82, 2], "the session answers after the deadline")
        XCTAssertEqual(try client.read(2), [1, RFBSecurityType.mirroirToken.rawValue])
    }

    /// Started on port 0, the Host rule names the port the system chose.
    func testThePortChosenBySystemIsTheOneHostMustName() throws {
        let port = try startHTTP(assets: ["/": ViewerAsset(contentType: "text/html; charset=utf-8",
                                                          bytes: Array("<p>viewer</p>".utf8))])
        let bound = try SocketClient(port: port)
        bound.send("GET / HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n")
        XCTAssertTrue(try bound.responseHead().hasPrefix("HTTP/1.1 200 "))

        let other = try SocketClient(port: port)
        other.send("GET / HTTP/1.1\r\nHost: 127.0.0.1:\(port == 1 ? 2 : port - 1)\r\n\r\n")
        XCTAssertTrue(try other.responseHead().hasPrefix("HTTP/1.1 403 "))
        let zero = try SocketClient(port: port)
        zero.send("GET / HTTP/1.1\r\nHost: 127.0.0.1:0\r\n\r\n")
        XCTAssertTrue(try zero.responseHead().hasPrefix("HTTP/1.1 403 "), "not the port that was asked for")
    }

    /// A client's binary frame, masked as RFC 6455 requires of a client.
    private static func maskedBinaryFrame(_ payload: [UInt8]) -> [UInt8] {
        let mask: [UInt8] = [0x37, 0xFA, 0x21, 0x3D]
        return [0x82, 0x80 | UInt8(payload.count)] + mask
            + payload.enumerated().map { $0.element ^ mask[$0.offset & 3] }
    }
}
