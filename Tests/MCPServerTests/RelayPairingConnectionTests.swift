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
// ABOUTME: The pairing client over real sockets: what its requests carry, what it does with a redirect, a slow answer and a closed connection.
// ABOUTME: A scripted TLS listener on loopback plays the relay, so URLSession's own behaviour is what is measured.

import Foundation
import XCTest
@testable import mirroir_mcp

final class RelayPairingConnectionTests: XCTestCase {

    /// Seconds the test relay leaves a connection idle before it closes it: long enough for
    /// the client to have seen the close.
    private static let idleGapSeconds: TimeInterval = 2
    private static let pending = #"{"error":"authorization_pending"}"#

    private var server: RelayScriptedHTTPServer?
    private var client: RelayPairingHTTPClient?

    override func tearDown() {
        client?.close()
        server?.stop()
    }

    private func start(certificate: RelayLoopbackServer.Certificate = .valid, trusted: Bool = true,
                       timeout: TimeInterval = RelayPairingLimits.requestTimeout,
                       script: @escaping @Sendable (RelayScriptedHTTPServer.Request) -> RelayScriptedHTTPServer.Answer
                           = { _ in .json(400, RelayPairingConnectionTests.pending) })
        throws -> (RelayScriptedHTTPServer, RelayPairingHTTPClient) {
        let server = try RelayScriptedHTTPServer(certificate: certificate, script: script)
        self.server = server
        let client = try RelayPairingHTTPClient(endpoint: try server.endpoint(),
                                                trustedCAFile: trusted ? server.rootFile : nil, timeout: timeout)
        self.client = client
        return (server, client)
    }

    private func reply(_ result: RelayPairingExchangeResult, file: StaticString = #filePath,
                       line: UInt = #line) throws -> RelayPairingReply {
        guard case .reply(let reply) = result else {
            XCTFail("expected an answer, got \(result)", file: file, line: line)
            throw CocoaError(.featureUnsupported)
        }
        return reply
    }

    func testAPollAfterACleanCloseIsAnAnswerOnANewConnection() throws {
        try pollAfterAClose(abruptly: false)
    }

    func testAPollAfterAnAbruptCloseIsAnAnswerOnANewConnection() throws {
        try pollAfterAClose(abruptly: true)
    }

    private func pollAfterAClose(abruptly: Bool) throws {
        let (server, client) = try start()
        let form = Data("a=1".utf8)
        _ = try reply(client.post(.token, form: form))
        let second = try reply(client.post(.token, form: form))
        XCTAssertTrue(second.reusedConnection, "a poll that follows at once reuses the connection")
        server.closeConnections(abruptly: abruptly)
        Thread.sleep(forTimeInterval: Self.idleGapSeconds)
        let third = try reply(client.post(.token, form: form))
        XCTAssertEqual(third.status, 400)
        XCTAssertFalse(third.reusedConnection, "the poll after the close goes out on a new connection")
        XCTAssertEqual(server.requests.map(\.connection), [0, 0, 1])
    }

    func testAPollInTheSameInstantAsTheCloseIsAnAnswerOrAFailureAndNeverAHang() throws {
        let timeout: TimeInterval = 2
        let (server, client) = try start(timeout: timeout)
        _ = try reply(client.post(.token, form: Data("a=1".utf8)))
        let started = Date()
        server.closeConnections(abruptly: true)
        switch client.post(.token, form: Data("a=1".utf8)) {
        case .reply(let reply): XCTAssertEqual(reply.status, 400)
        case .failed: break
        case .certificateInvalid(let detail): XCTFail("a closed connection is not a certificate failure: \(detail)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), timeout + 1)
    }

    // MARK: - What a request carries

    func testNoCookieNoOriginNoAuthorizationAndNoSecFetchSiteAreSent() throws {
        let (server, client) = try start { _ in
            .json(400, RelayPairingConnectionTests.pending, headers: ["Set-Cookie": "sid=1; Path=/; Secure"])
        }
        let form = Data("client_id=mirroir-connector&device_name=studio+%28Mac+mini%29".utf8)
        _ = try reply(client.post(.deviceAuthorization, form: form))
        _ = try reply(client.post(.token, form: form))
        let requests = server.requests
        XCTAssertEqual(requests.map(\.path), ["/pair/device_authorization", "/pair/token"])
        for request in requests {
            XCTAssertEqual(request.method, "POST")
            XCTAssertEqual(request.body, form)
            XCTAssertEqual(request.header("Content-Type"), "application/x-www-form-urlencoded")
            XCTAssertEqual(request.header("Accept"), "application/json")
            XCTAssertEqual(request.header("User-Agent"), RelayEndpoint.agent)
            for name in ["Cookie", "Origin", "Authorization", "Sec-Fetch-Site", "Referer"] {
                XCTAssertNil(request.header(name), "\(name) is sent on \(request.path)")
            }
        }
    }

    func testARedirectIsReturnedAndNotFollowed() throws {
        let (server, client) = try start { request in
            .init(status: 307, headers: ["Location": "https://localhost/elsewhere\(request.path)"])
        }
        let answer = try reply(client.post(.token, form: Data("a=1".utf8)))
        XCTAssertEqual(answer.status, 307)
        XCTAssertEqual(server.requests.map(\.path), ["/pair/token"], "nothing is sent to the place a redirect names")
    }

    func testAnOversizeBodyStillGivesTheStatusAndTheHeader() throws {
        let large = Data(repeating: UInt8(ascii: "x"), count: 4 * RelayPairingLimits.maxBodyBytes)
        let (_, client) = try start { _ in .init(status: 429, headers: ["Retry-After": "30"], body: large) }
        let answer = try reply(client.post(.token, form: Data("a=1".utf8)))
        XCTAssertEqual(answer.status, 429)
        XCTAssertEqual(answer.retryAfter, "30")
        XCTAssertTrue(answer.body.isEmpty, "a body past the cap is dropped whole")
        let largest = Data(repeating: UInt8(ascii: "y"), count: RelayPairingLimits.maxBodyBytes)
        self.client?.close()
        server?.stop()
        let (_, second) = try start { _ in .init(status: 503, body: largest) }
        XCTAssertEqual(try reply(second.post(.token, form: Data("a=1".utf8))).body, largest)
    }

    func testAnAnswerSentOneByteAtATimeEndsAtTheTimeout() throws {
        let timeout: TimeInterval = 2
        let (_, client) = try start(timeout: timeout) { _ in
            var answer = RelayScriptedHTTPServer.Answer.json(400, RelayPairingConnectionTests.pending)
            answer.byteEvery = 0.25
            return answer
        }
        let started = Date()
        guard case .failed = client.post(.token, form: Data("a=1".utf8)) else {
            return XCTFail("an answer that takes longer than the timeout is no answer")
        }
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertGreaterThanOrEqual(elapsed, timeout - 0.1)
        XCTAssertLessThan(elapsed, timeout + 1.5, "each byte must not restart the timeout")
    }

    // MARK: - The certificate

    func testARefusedCertificateSendsNothing() throws {
        for (certificate, trusted) in [(RelayLoopbackServer.Certificate.valid, false), (.expired, true),
                                       (.forAnotherName, true)] {
            let (server, client) = try start(certificate: certificate, trusted: trusted)
            guard case .certificateInvalid(let detail) = client.post(.deviceAuthorization, form: Data("a=1".utf8)) else {
                XCTFail("\(certificate), trusted \(trusted): the request must end on the certificate")
                continue
            }
            XCTAssertFalse(detail.isEmpty)
            XCTAssertTrue(server.requests.isEmpty, "no byte of a request reaches a relay whose certificate is refused")
            client.close()
            server.stop()
        }
    }

    func testAnUnreadableCAFileIsRefused() throws {
        let path = NSTemporaryDirectory() + "pairing-ca-\(UUID().uuidString).pem"
        try Data("not a certificate".utf8).write(to: URL(fileURLWithPath: path))
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertThrowsError(try RelayPairingHTTPClient(endpoint: try RelayEndpoint("https://localhost"),
                                                        trustedCAFile: path)) {
            XCTAssertEqual($0 as? RelayServerTrust.TrustError, .noCertificate(path))
        }
    }

    // MARK: - The tunnel's upgrade and the pairing's connection

    func testTheUpgradeArrivesAsTheFirstRequestOfItsOwnConnection() throws {
        try upgrade(afterClosingThePairingClient: true)
    }

    func testTheUpgradeNeverUsesAnOpenIdlePairingConnection() throws {
        try upgrade(afterClosingThePairingClient: false)
    }

    private func upgrade(afterClosingThePairingClient closes: Bool) throws {
        let (server, client) = try start()
        _ = try reply(client.post(.deviceAuthorization, form: Data("a=1".utf8)))
        _ = try reply(client.post(.token, form: Data("a=1".utf8)))
        if closes { client.close() }
        let ended = expectation(description: "the dial ended")
        let dialer = try RelayWebSocketDialer(trustedCAFile: server.rootFile)
        let transport = dialer.dial(try server.endpoint()) { event in
            if case .ended = event { ended.fulfill() }
        }
        wait(for: [ended], timeout: 10)
        withExtendedLifetime(transport) {}
        let upgrades = server.requests.filter { $0.header("Upgrade")?.lowercased() == "websocket" }
        let upgrade = try XCTUnwrap(upgrades.first, "the dial sent no upgrade")
        XCTAssertEqual(upgrades.count, 1)
        XCTAssertEqual(upgrade.path, RelayTunnelLimits.path)
        XCTAssertEqual(upgrade.indexOnConnection, 0, "the upgrade is the first request of its connection")
        let pairingConnections = Set(server.requests.filter { $0.method == "POST" }.map(\.connection))
        XCTAssertFalse(pairingConnections.contains(upgrade.connection), "the upgrade used a pairing connection")
    }
}
