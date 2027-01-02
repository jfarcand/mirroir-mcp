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
// ABOUTME: Tests /connect of the loopback viewer: links, questions, states and sign-out over the real responder.
// ABOUTME: Another site's page, a proxied page and the public listener can put no question on the Mac.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class ViewerConnectRouteTests: XCTestCase {

    private static let port: UInt16 = 7_422
    private static let proxy = "https://phone.tailnet.ts.net"
    private let own = "127.0.0.1:\(port)"
    private var hub: ViewerHub!
    private var access: ViewerAccess!

    override func setUp() {
        super.setUp()
        hub = ViewerFixtures.hub(stream: FedFrameStream(), caller: RecordingToolCaller())
        access = ViewerFixtures.access()
    }

    private func send(_ method: String, host: String? = nil, origin: String? = nil,
                      authorization: String? = nil) throws -> (status: Int, body: [String: String]) {
        var headers = ["host": host ?? own]
        headers["origin"] = origin
        headers["authorization"] = authorization
        let request = HTTPRequest(method: method, path: ViewerConnectRoute.path, headers: headers, body: Data())
        let config = ViewerEndpointConfig(port: Self.port, gate: AccessGate(credential: .viewer(access)),
                                          allowedOrigins: [Self.proxy])
        let responder = ViewerHTTPRoutes.loopbackResponder(endpoint: { config }, access: access, hub: hub, assets: [:])
        XCTAssertNil(responder.upgrade(request, .ignored))
        let response: HTTPResponse
        if let refusal = responder.refuse(request, .ignored) {
            response = refusal
        } else {
            guard case .whole(let whole) = responder.respond(request, RecordingExchangeChannel()) else {
                throw URLError(.badServerResponse)
            }
            response = whole
            XCTAssertEqual(response.headers["Cache-Control"], "no-store")
        }
        return (response.status, (try? JSONDecoder().decode([String: String].self, from: response.body)) ?? [:])
    }

    private var link: String { "Mirroir-Link " + ViewerLink.code(serveToken: ViewerFixtures.serveToken) }

    func testALinkBecomesATokenThatOpensTheSocketUntilSignOut() throws {
        let letIn = try send("POST", origin: "http://\(own)", authorization: link)
        XCTAssertEqual(letIn.status, 200)
        let token = try XCTUnwrap(letIn.body["token"])
        XCTAssertTrue(access.admits(token))
        XCTAssertEqual(try send("GET", authorization: "Bearer \(token)").body, ["state": "allowed"])
        XCTAssertEqual(try send("DELETE", authorization: "Bearer \(token)").status, 200)
        XCTAssertFalse(access.admits(token))
        XCTAssertEqual(try send("GET", authorization: "Bearer \(token)").status, 401)
    }

    func testTheServeTokenIsNoLinkAndNoViewerToken() throws {
        XCTAssertEqual(try send("POST", origin: "http://\(own)",
                                authorization: "Mirroir-Link \(ViewerFixtures.serveToken)").status, 401)
        XCTAssertEqual(try send("GET", authorization: "Bearer \(ViewerFixtures.serveToken)").status, 401)
        XCTAssertEqual(try send("GET").status, 401)
    }

    func testAPageOfThisMacMayAskAndIsGivenANumberNotAccess() throws {
        for host in [own, "localhost:\(Self.port)"] {
            access = ViewerFixtures.access()
            let asked = try send("POST", host: host, origin: "http://\(host)")
            XCTAssertEqual(asked.status, 200)
            XCTAssertEqual(asked.body["state"], "waiting")
            XCTAssertEqual(asked.body["number"]?.count, 4)
            XCTAssertFalse(access.admits(asked.body["token"]))
        }
    }

    func testNoOtherSitePutsAQuestionOnTheMac() throws {
        let proxyHost = "phone.tailnet.ts.net"
        for (host, origin) in [(own, "https://evil.example"), (own, nil), (own, "http://localhost:\(Self.port)"),
                               ("evil.example", "http://evil.example"), (proxyHost, Self.proxy), (own, Self.proxy),
                               (proxyHost, "http://\(proxyHost)")] as [(String, String?)] {
            let refused = try send("POST", host: host, origin: origin)
            XCTAssertEqual(refused.status, 403, "\(host) \(origin ?? "none")")
        }
        // The next question is the first: nothing above counted or left one open.
        XCTAssertEqual(try send("POST", origin: "http://\(own)").status, 200)
    }

    func testAPageThroughAnAllowedProxyComesInWithALinkOnly() throws {
        XCTAssertEqual(try send("POST", host: "phone.tailnet.ts.net", origin: Self.proxy, authorization: link).status, 200)
        XCTAssertEqual(try send("POST", origin: "https://evil.example", authorization: link).status, 403)
    }

    func testOtherMethodsAreRefused() throws {
        XCTAssertEqual(try send("PUT", origin: "http://\(own)").status, 405)
    }
}
