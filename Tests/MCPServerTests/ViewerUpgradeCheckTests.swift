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
// ABOUTME: Tests for the viewer's request checks: Host, Origin, the WebSocket handshake fields and the token subprotocol.
// ABOUTME: Each refusal is checked on its own, and the 101 answer is checked never to carry the token.

import XCTest
@testable import mirroir_mcp

final class ViewerUpgradeCheckTests: XCTestCase {

    private let token = String(repeating: "ab", count: 32)
    private var config: ViewerEndpointConfig {
        ViewerEndpointConfig(port: 8766, gate: AccessGate(credential: .viewer(ViewerFixtures.access(admitting: token))), allowedOrigins: ["https://douche.tail.ts.net"])
    }

    private func upgrade(_ overrides: [String: String?] = [:], method: String = "GET",
                         path: String = ViewerUpgradeCheck.socketPath) -> HTTPRequest {
        var headers: [String: String] = [
            "host": "localhost:8766",
            "origin": "http://localhost:8766",
            "upgrade": "websocket",
            "connection": "keep-alive, Upgrade",
            "sec-websocket-version": "13",
            "sec-websocket-key": "dGhlIHNhbXBsZSBub25jZQ==",
            "sec-websocket-protocol": "\(ViewerUpgradeCheck.protocolName), \(ViewerUpgradeCheck.tokenPrefix)\(token)",
        ]
        for (name, value) in overrides { headers[name] = value }
        return HTTPRequest(method: method, path: path, headers: headers, body: Data())
    }

    private func status(_ verdict: ViewerUpgradeCheck.Verdict) -> Int? {
        if case .refuse(let response) = verdict { return response.status }
        return nil
    }

    func testAGoodUpgradeIsAccepted() {
        XCTAssertEqual(ViewerUpgradeCheck.judge(upgrade(), config: config),
                       .upgrade(acceptKey: "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="))
        XCTAssertEqual(ViewerUpgradeCheck.judge(
            upgrade(["host": "127.0.0.1:8766", "origin": "http://127.0.0.1:8766"]), config: config),
            .upgrade(acceptKey: "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="))
    }

    func testAnotherHostIsRefusedEvenForThePage() {
        XCTAssertEqual(status(ViewerUpgradeCheck.judge(upgrade(["host": "evil.example:8766"]), config: config)), 403)
        XCTAssertEqual(status(ViewerUpgradeCheck.judge(upgrade(["host": "localhost:9999"]), config: config)), 403)
        XCTAssertEqual(status(ViewerUpgradeCheck.judge(upgrade(["host": nil]), config: config)), 403)
        XCTAssertEqual(status(ViewerUpgradeCheck.judge(
            upgrade(["host": "evil.example"], path: "/"), config: config)), 403)
    }

    func testThePageIsServedOnALoopbackHost() {
        XCTAssertEqual(ViewerUpgradeCheck.judge(upgrade(path: "/"), config: config), .serve)
    }

    func testAnotherOriginIsRefused() {
        XCTAssertEqual(status(ViewerUpgradeCheck.judge(upgrade(["origin": "http://evil.example"]), config: config)), 403)
        XCTAssertEqual(status(ViewerUpgradeCheck.judge(upgrade(["origin": nil]), config: config)), 403)
        // The page's origin must be the Host the request came to.
        XCTAssertEqual(status(ViewerUpgradeCheck.judge(upgrade(["origin": "http://127.0.0.1:8766"]), config: config)), 403)
    }

    func testAnAllowedOriginAndItsHostPass() {
        let proxied = upgrade(["host": "douche.tail.ts.net", "origin": "https://douche.tail.ts.net"])
        XCTAssertEqual(ViewerUpgradeCheck.judge(proxied, config: config),
                       .upgrade(acceptKey: "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="))
    }

    func testAWrongOrMissingTokenIsRefused() {
        let wrong = "\(ViewerUpgradeCheck.protocolName), \(ViewerUpgradeCheck.tokenPrefix)\(String(repeating: "cd", count: 32))"
        XCTAssertEqual(status(ViewerUpgradeCheck.judge(upgrade(["sec-websocket-protocol": wrong]), config: config)), 401)
        XCTAssertEqual(status(ViewerUpgradeCheck.judge(
            upgrade(["sec-websocket-protocol": ViewerUpgradeCheck.protocolName]), config: config)), 401)
        XCTAssertEqual(status(ViewerUpgradeCheck.judge(
            upgrade(["sec-websocket-protocol": "\(ViewerUpgradeCheck.tokenPrefix)\(token)"]), config: config)), 400,
            "the server can only answer with the fixed name, so it must be offered")
    }

    func testMalformedHandshakesAreRefused() {
        XCTAssertEqual(status(ViewerUpgradeCheck.judge(upgrade(["sec-websocket-version": "8"]), config: config)), 400)
        XCTAssertEqual(status(ViewerUpgradeCheck.judge(upgrade(["sec-websocket-key": "c2hvcnQ="]), config: config)), 400)
        XCTAssertEqual(status(ViewerUpgradeCheck.judge(upgrade(["upgrade": nil]), config: config)), 400)
        XCTAssertEqual(status(ViewerUpgradeCheck.judge(upgrade(["connection": "close"]), config: config)), 400)
        XCTAssertEqual(status(ViewerUpgradeCheck.judge(upgrade(method: "POST"), config: config)), 405)
    }

    func testTheSwitchingProtocolsAnswerNeverCarriesTheToken() {
        let answer = String(decoding: ViewerUpgradeCheck.switchingProtocols(acceptKey: "abc="), as: UTF8.self)
        XCTAssertTrue(answer.hasPrefix("HTTP/1.1 101 Switching Protocols\r\n"))
        XCTAssertTrue(answer.contains("Sec-WebSocket-Protocol: \(ViewerUpgradeCheck.protocolName)\r\n"))
        XCTAssertTrue(answer.contains("Sec-WebSocket-Accept: abc=\r\n"))
        XCTAssertFalse(answer.contains(ViewerUpgradeCheck.tokenPrefix))
        XCTAssertTrue(answer.hasSuffix("\r\n\r\n"))
    }

    func testWebSocketHeadersMayNotBeSentTwice() {
        let head = "GET /rfb HTTP/1.1\r\nHost: localhost:8766\r\nSec-WebSocket-Protocol: a\r\nSec-WebSocket-Protocol: b\r\n\r\n"
        guard case .rejected(let response) = HTTPRequestParser.head(of: Data(head.utf8)) else {
            return XCTFail("a doubled subprotocol header must be refused")
        }
        XCTAssertEqual(response.status, 400)
    }
}
