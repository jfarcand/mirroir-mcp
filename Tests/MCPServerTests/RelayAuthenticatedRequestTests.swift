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
// ABOUTME: How a request admitted with a valid OAuth access token reaches the relay tunnel stream it came on.
// ABOUTME: The public router's report, then the real TLS listener behind an announced loopback connection.

import Network
import os
import XCTest
@testable import mirroir_mcp

final class RelayAuthenticatedRequestTests: XCTestCase {

    private var fixture: OAuthTestServer!
    private var listener: NetworkHTTPServer?
    private var certificates: TLSTestCertificates?
    private var splices: [PrefaceSplice] = []

    override func setUpWithError() throws {
        fixture = try OAuthTestServer()
    }

    override func tearDown() {
        splices.forEach { $0.stop() }
        listener?.stop()
        certificates?.remove()
        fixture = nil
    }

    /// Counts the reports a head check makes.
    private final class Reports: @unchecked Sendable {
        // @unchecked Sendable: `count` is guarded by its lock.
        private let count = OSAllocatedUnfairLock(initialState: 0)
        var value: Int { count.withLock { $0 } }
        var report: HTTPAuthenticationReport { HTTPAuthenticationReport { [self] in increment() } }
        func increment() { count.withLock { $0 += 1 } }
    }

    private func routes() throws -> PublicRoutes {
        let mcp = MCPHTTPEndpoint.Config(gate: try XCTUnwrap(fixture.server.gate(for: fixture.mcp)), allowedOrigins: [])
        let hub = ViewerFixtures.hub(stream: FedFrameStream(), caller: RecordingToolCaller())
        return PublicRoutes(
            publicURL: try PublicURL(OAuthTestServer.issuer), authorization: fixture.server, mcp: mcp,
            mcpReply: { _, _ in .whole(.text(200, "mcp")) },
            viewer: PublicViewerRoutes(hub: hub, gate: try XCTUnwrap(fixture.server.gate(for: fixture.rfb))),
            guests: nil, owner: nil)
    }

    private func accessToken(_ overrides: [String: String?] = [:]) throws -> String {
        let issued = try OAuthTestServer.json(fixture.exchange(try fixture.code(overrides)))
        return try XCTUnwrap(issued["access_token"] as? String)
    }

    private func mcpHead(bearer: String?) -> HTTPRequest {
        var headers = ["host": "phone.example.com", "content-type": "application/json"]
        headers["authorization"] = bearer.map { "Bearer \($0)" }
        return HTTPRequest(method: "POST", path: MCPHTTPEndpoint.path, headers: headers, body: Data())
    }

    // MARK: - The router's report

    func testOnlyAValidAccessTokenIsReported() throws {
        let responder = PublicListenerRouter.responder(try routes())
        let reports = Reports()
        XCTAssertNil(responder.refuse(mcpHead(bearer: try accessToken()), reports.report))
        XCTAssertEqual(reports.value, 1)

        XCTAssertEqual(responder.refuse(mcpHead(bearer: nil), reports.report)?.status, 401)
        XCTAssertEqual(responder.refuse(mcpHead(bearer: "mirroir_at_forged"), reports.report)?.status, 401)
        let metadata = try XCTUnwrap(OAuthMetadata.protectedResourceURL(for: fixture.mcp.identifier))
        let wellKnown = HTTPRequest(method: "GET", path: metadata.path, headers: ["host": "phone.example.com"],
                                    body: Data())
        XCTAssertNil(responder.refuse(wellKnown, reports.report), "the metadata needs no token")
        XCTAssertEqual(reports.value, 1, "no token, a forged one, or a token-less endpoint is never reported")
    }

    func testTheStaticServeTokenIsNeverReported() {
        let token = String(repeating: "ab", count: 32)
        let config = MCPHTTPEndpoint.Config(gate: AccessGate(credential: .serveToken(token)), allowedOrigins: [])
        let reports = Reports()
        XCTAssertNil(MCPHTTPEndpoint.refusalBeforeBody(mcpHead(bearer: token), config: config,
                                                       report: reports.report))
        XCTAssertEqual(reports.value, 0)
    }

    func testTheViewerSocketReportsItsAccessToken() throws {
        let responder = PublicListenerRouter.responder(try routes())
        let token = try accessToken(["resource": "https://phone.example.com/rfb", "scope": "viewer"])
        let offered = { (token: String) in
            "\(ViewerUpgradeCheck.protocolName), \(ViewerUpgradeCheck.tokenPrefix)\(token)"
        }
        var headers = ["host": "phone.example.com", "origin": OAuthTestServer.issuer, "upgrade": "websocket",
                       "connection": "Upgrade", "sec-websocket-version": "13",
                       "sec-websocket-key": "dGhlIHNhbXBsZSBub25jZQ==", "sec-websocket-protocol": offered(token)]
        let reports = Reports()
        let upgrade = HTTPRequest(method: "GET", path: ViewerUpgradeCheck.socketPath, headers: headers, body: Data())
        guard case .accepted? = responder.upgrade(upgrade, reports.report) else { return XCTFail("upgraded") }
        XCTAssertEqual(reports.value, 1)

        headers["sec-websocket-protocol"] = offered("forged")
        let forged = HTTPRequest(method: "GET", path: ViewerUpgradeCheck.socketPath, headers: headers, body: Data())
        guard case .refused? = responder.upgrade(forged, reports.report) else { return XCTFail("refused") }
        XCTAssertEqual(reports.value, 1)
    }

    // MARK: - Through the listener

    /// The public listener in relay mode, answering with the production router.
    private func startListener(relayed: RelayedPeers) throws -> UInt16 {
        let certificates = try TLSTestCertificates()
        self.certificates = certificates
        try certificates.makeChain()
        let identity = try TLSIdentityLoader.load(certificatePath: certificates.path("fullchain.pem"),
                                                  keyPath: certificates.path("leaf.key"))
        let server = NetworkHTTPServer(mode: .publicTLS(port: 0, identity: identity, relayed: relayed),
                                       limits: .none) { _ in }
        listener = server
        try server.start(responder: PublicListenerRouter.responder(try routes()))
        return try XCTUnwrap(server.boundPort)
    }

    private let header = ProxyProtocolV2.header(for: .init(
        family: .ipv4, sourceAddress: [203, 0, 113, 7], destinationAddress: [198, 51, 100, 10],
        sourcePort: 51_234, destinationPort: 443, sni: "phone.example.com"))

    private func post(bearer: String, to port: UInt16) throws -> String {
        let client = try TLSTestClient(port: port)
        client.send("POST /mcp HTTP/1.1\r\nHost: phone.example.com\r\nAuthorization: Bearer \(bearer)\r\n"
            + "Content-Type: application/json\r\nContent-Length: 2\r\n\r\n{}")
        return client.readUntilClosed()
    }

    func testAnAuthenticatedRequestOnATunnelConnectionReachesItsStream() throws {
        let peers = RelayedPeers()
        let port = try startListener(relayed: peers)
        let reports = Reports()
        let splice = try PrefaceSplice(upstream: port, preface: header, announcingTo: peers,
                                       onAuthenticated: { reports.increment() })
        splices.append(splice)
        let token = try accessToken()

        XCTAssertTrue(try post(bearer: token, to: splice.port).hasPrefix("HTTP/1.1 200"))
        XCTAssertEqual(reports.value, 1)
        XCTAssertTrue(try post(bearer: "mirroir_at_forged", to: splice.port).hasPrefix("HTTP/1.1 401"))
        XCTAssertEqual(reports.value, 1, "a refused token reaches no stream")
    }

    func testAConnectionNoTunnelAnnouncedReachesNoStream() throws {
        let peers = RelayedPeers()
        let port = try startListener(relayed: peers)
        let reports = Reports()
        // Announced by nobody: the splice writes no header and tells no tunnel.
        let splice = try PrefaceSplice(upstream: port, preface: [], announcingTo: nil,
                                       onAuthenticated: { reports.increment() })
        splices.append(splice)
        XCTAssertTrue(try post(bearer: try accessToken(), to: splice.port).hasPrefix("HTTP/1.1 200"))
        XCTAssertEqual(reports.value, 0)
    }
}
