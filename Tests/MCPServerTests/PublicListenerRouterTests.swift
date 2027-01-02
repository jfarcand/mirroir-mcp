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
// ABOUTME: Tests the public URL rules and the public router's head decisions: Host, the OAuth body cap, lanes, the
// ABOUTME: viewer routes on and off, and the exact-origin rule of the viewer's WebSocket.

import XCTest
@testable import mirroir_mcp

final class PublicListenerRouterTests: XCTestCase {

    private var fixture: OAuthTestServer!

    override func setUpWithError() throws {
        fixture = try OAuthTestServer()
    }

    override func tearDown() {
        fixture = nil
    }

    func testAPublicURLIsAnHTTPSHostAndNothingMore() throws {
        let url = try PublicURL("https://Phone.Example.com/")
        XCTAssertEqual(url.host, "phone.example.com")
        XCTAssertEqual(url.authority, "phone.example.com")
        XCTAssertEqual(url.origin, "https://phone.example.com")
        XCTAssertEqual(url.resource(at: "/mcp")?.canonical, "https://phone.example.com/mcp")
        XCTAssertNil(try PublicURL("https://phone.example.com:443").port)
        XCTAssertEqual(try PublicURL("https://localhost:8443").authority, "localhost:8443")

        XCTAssertThrowsError(try PublicURL("http://phone.example.com")) {
            XCTAssertEqual($0 as? PublicURL.ParseError, .notHTTPS("http://phone.example.com"))
        }
        for refused in ["https://phone.example.com/mcp", "https://phone.example.com?x=1", "https://u@phone.example.com",
                        "https://phone.example.com#f"] {
            XCTAssertThrowsError(try PublicURL(refused), refused) {
                XCTAssertEqual($0 as? PublicURL.ParseError, .extraParts(refused))
            }
        }
        XCTAssertThrowsError(try PublicURL("https://[::1]"))
        XCTAssertThrowsError(try PublicURL("https://"))
    }

    func testTheHostHeaderMustNameTheAuthority() throws {
        let url = try PublicURL("https://phone.example.com")
        XCTAssertTrue(url.accepts(hostHeader: "phone.example.com"))
        XCTAssertTrue(url.accepts(hostHeader: "PHONE.example.com:443"))
        XCTAssertFalse(url.accepts(hostHeader: "phone.example.com:8443"))
        XCTAssertFalse(url.accepts(hostHeader: "127.0.0.1"))
        XCTAssertFalse(url.accepts(hostHeader: nil))
        let ported = try PublicURL("https://localhost:9443")
        XCTAssertTrue(ported.accepts(hostHeader: "localhost:9443"))
        XCTAssertFalse(ported.accepts(hostHeader: "localhost"))
    }

    private func routes(viewer: Bool) throws -> PublicRoutes {
        let url = try PublicURL(OAuthTestServer.issuer)
        let mcp = MCPHTTPEndpoint.Config(gate: try XCTUnwrap(fixture.server.gate(for: fixture.mcp)), allowedOrigins: [])
        let hub = ViewerFixtures.hub(stream: FedFrameStream(), caller: RecordingToolCaller())
        return PublicRoutes(
            publicURL: url, authorization: fixture.server, mcp: mcp,
            mcpReply: { _, _ in .whole(.text(200, "mcp")) },
            viewer: viewer ? PublicViewerRoutes(hub: hub, gate: try XCTUnwrap(fixture.server.gate(for: fixture.rfb)))
                : nil,
            guests: nil, owner: nil)
    }

    private func request(_ method: String, _ path: String, headers: [String: String] = [:]) -> HTTPRequest {
        var all = ["host": "phone.example.com"]
        all.merge(headers) { _, given in given }
        return HTTPRequest(method: method, path: path, headers: all, body: Data())
    }

    func testEveryRefusalCarriesHSTSAndAWrongHostIsMisdirected() throws {
        let responder = PublicListenerRouter.responder(try routes(viewer: false))
        let misdirected = try XCTUnwrap(responder.refuse(request("GET", "/mcp", headers: ["host": "evil.example"]), .ignored))
        XCTAssertEqual(misdirected.status, 421)
        XCTAssertEqual(misdirected.headers["Strict-Transport-Security"], PublicListenerRouter.strictTransportSecurity)
        XCTAssertEqual(responder.refuse(request("GET", "/nowhere"), .ignored)?.status, 404)
        XCTAssertEqual(responder.refuse(request("POST", "/mcp"), .ignored)?.status, 401, "/mcp keeps the endpoint's own checks")
    }

    func testAnOversizedOAuthBodyIsRefusedFromItsHead() throws {
        let responder = PublicListenerRouter.responder(try routes(viewer: false))
        let big = request("POST", OAuthMetadata.tokenPath, headers: ["content-length": "70000"])
        XCTAssertEqual(responder.refuse(big, .ignored)?.status, 413)
        XCTAssertNil(responder.refuse(request("POST", OAuthMetadata.tokenPath, headers: ["content-length": "100"]), .ignored))
        XCTAssertEqual(responder.lane(big), .authorization)
        XCTAssertEqual(responder.lane(request("POST", "/mcp")), .device)
    }

    func testTheOAuthAnswersCarryHSTSAndTheRealPeer() throws {
        let responder = PublicListenerRouter.responder(try routes(viewer: false))
        let reply = responder.respond(request("GET", OAuthMetadata.authorizationServerPath), RecordingExchangeChannel())
        guard case .whole(let response) = reply else { return XCTFail("\(reply)") }
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(response.headers["Strict-Transport-Security"], PublicListenerRouter.strictTransportSecurity)
    }

    func testWithoutTheViewerItsRoutesDoNotExist() throws {
        let responder = PublicListenerRouter.responder(try routes(viewer: false))
        XCTAssertEqual(responder.refuse(request("GET", "/viewer/"), .ignored)?.status, 404)
        XCTAssertEqual(responder.refuse(request("GET", "/viewer"), .ignored)?.status, 404)
        XCTAssertNil(responder.upgrade(request("GET", "/rfb"), .ignored))
        XCTAssertEqual(responder.refuse(request("GET", "/rfb"), .ignored)?.status, 404)
    }

    func testTheViewerPageTakesGETOnTheAuthorizationLane() throws {
        let responder = PublicListenerRouter.responder(try routes(viewer: true))
        XCTAssertNil(responder.refuse(request("GET", "/viewer/app.js"), .ignored))
        XCTAssertEqual(responder.lane(request("GET", "/viewer/app.js")), .authorization)
        XCTAssertEqual(responder.refuse(request("POST", "/viewer/"), .ignored)?.status, 405)
        XCTAssertEqual(responder.refuse(request("GET", "/viewer/missing.js"), .ignored)?.status, 404)
    }

    func testAViewerGETThatDeclaresABodyIsRefusedFromItsHead() throws {
        let responder = PublicListenerRouter.responder(try routes(viewer: true))
        XCTAssertEqual(responder.refuse(request("GET", "/viewer/app.js", headers: ["content-length": "4000000"]),
                                        .ignored)?.status, 413, "a body nobody reads is never waited for")
        XCTAssertEqual(responder.refuse(request("GET", "/viewer/app.js", headers: ["content-length": "1"]),
                                        .ignored)?.status, 413)
        XCTAssertNil(responder.refuse(request("GET", "/viewer/app.js", headers: ["content-length": "0"]), .ignored))
    }

    private func refusedStatus(_ upgrade: HTTPUpgrade?) -> Int? {
        guard case .refused(let response)? = upgrade else { return nil }
        return response.status
    }

    func testTheViewerSocketTakesTheExactPublicOrigin() throws {
        let responder = PublicListenerRouter.responder(try routes(viewer: true))
        let socket: [String: String] = ["upgrade": "websocket", "connection": "Upgrade", "sec-websocket-version": "13",
                                        "sec-websocket-key": "dGhlIHNhbXBsZSBub25jZQ==",
                                        "sec-websocket-protocol": "mirroir.rfb, mirroir.token.nope"]
        var headers = socket
        headers["origin"] = "https://phone.example.com.evil.example"
        XCTAssertEqual(refusedStatus(responder.upgrade(request("GET", "/rfb", headers: headers), .ignored)), 403)
        headers["origin"] = OAuthTestServer.issuer
        XCTAssertEqual(refusedStatus(responder.upgrade(request("GET", "/rfb", headers: headers), .ignored)), 401,
                       "the right origin reaches the gate, which refuses an unknown token")
        headers["host"] = "evil.example"
        XCTAssertEqual(refusedStatus(responder.upgrade(request("GET", "/rfb", headers: headers), .ignored)), 421)
        XCTAssertNil(responder.upgrade(request("GET", "/mcp"), .ignored))
    }
}
