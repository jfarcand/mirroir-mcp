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
// ABOUTME: Tests the viewer's shared routes and the loopback responder's head decisions without a socket: Host before
// ABOUTME: 404, GET only, /rfb taken by the upgrade alone, the hand-off of each verdict, and the page's response headers.

import XCTest
@testable import mirroir_mcp

final class ViewerHTTPRoutesTests: XCTestCase {

    private let token = String(repeating: "cd", count: 32)
    private let port: UInt16 = 7_421
    private let page = ViewerAsset(contentType: "text/html; charset=utf-8", bytes: Array("<p>viewer</p>".utf8))
    private var hub: ViewerHub!

    override func setUp() {
        super.setUp()
        hub = ViewerFixtures.hub(stream: FedFrameStream(), caller: RecordingToolCaller())
    }

    private func responder(allowedOrigins: Set<String> = []) -> HTTPResponder {
        let access = ViewerFixtures.access(admitting: token)
        let config = ViewerEndpointConfig(port: port, gate: AccessGate(credential: .viewer(access)),
                                          allowedOrigins: allowedOrigins)
        return ViewerHTTPRoutes.loopbackResponder(endpoint: { config }, access: access, hub: hub, assets: ["/": page])
    }

    private func request(_ method: String, _ path: String, headers: [String: String] = [:]) -> HTTPRequest {
        var all = ["host": "127.0.0.1:\(port)"]
        all.merge(headers) { _, given in given }
        return HTTPRequest(method: method, path: path, headers: all, body: Data())
    }

    private var socketHeaders: [String: String] {
        ["origin": "http://127.0.0.1:\(port)", "upgrade": "websocket", "connection": "Upgrade",
         "sec-websocket-version": "13", "sec-websocket-key": "dGhlIHNhbXBsZSBub25jZQ==",
         "sec-websocket-protocol": "mirroir.rfb, mirroir.token.\(token)"]
    }

    private func refusedStatus(_ upgrade: HTTPUpgrade?) -> Int? {
        guard case .refused(let response)? = upgrade else { return nil }
        return response.status
    }

    private func isAccepted(_ upgrade: HTTPUpgrade?) -> Bool {
        guard case .accepted? = upgrade else { return false }
        return true
    }

    func testAKnownFileWithTheRightHostIsServedWithItsHeaders() throws {
        let responder = responder()
        XCTAssertNil(responder.refuse(request("GET", "/"), .ignored))
        XCTAssertEqual(responder.lane(request("GET", "/")), .device)
        let reply = responder.respond(request("GET", "/"), RecordingExchangeChannel())
        guard case .whole(let response) = reply else { return XCTFail("\(reply)") }
        XCTAssertEqual(response, ViewerHTTPRoutes.response(for: page))
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(response.body, Data(page.bytes))
        XCTAssertEqual(response.headers["Content-Security-Policy"], ViewerHTTPRoutes.contentSecurityPolicy)
        XCTAssertEqual(response.headers["X-Content-Type-Options"], "nosniff")
        XCTAssertEqual(response.headers["Cache-Control"], "no-store")
    }

    func testAnUnknownPathIsRefusedAtTheHead() {
        XCTAssertEqual(responder().refuse(request("GET", "/missing.js"), .ignored), ViewerHTTPRoutes.notFound)
    }

    func testHostIsJudgedBeforeTheFileIsLookedUp() {
        let responder = responder()
        XCTAssertEqual(responder.refuse(request("GET", "/", headers: ["host": "rebound.example:\(port)"]), .ignored)?.status, 403)
        XCTAssertEqual(responder.refuse(request("GET", "/missing.js", headers: ["host": "rebound.example"]), .ignored)?.status,
                       403, "a wrong Host learns nothing about which paths exist")
        XCTAssertEqual(responder.refuse(request("GET", "/", headers: ["host": "127.0.0.1:\(port + 1)"]), .ignored)?.status, 403)
        XCTAssertNil(responder.refuse(request("GET", "/", headers: ["host": "localhost:\(port)"]), .ignored))
    }

    func testOnlyGETIsServed() {
        let responder = responder()
        XCTAssertEqual(responder.refuse(request("POST", "/"), .ignored), ViewerHTTPRoutes.getOnly)
        XCTAssertEqual(ViewerHTTPRoutes.getOnly.status, 405)
        XCTAssertEqual(ViewerHTTPRoutes.getOnly.headers["Allow"], "GET")
        XCTAssertEqual(refusedStatus(responder.upgrade(request("POST", "/rfb", headers: socketHeaders), .ignored)), 405)
    }

    func testOnlyTheSocketPathLeavesHTTP() {
        let responder = responder()
        XCTAssertNil(responder.upgrade(request("GET", "/", headers: socketHeaders), .ignored))
        XCTAssertNil(responder.upgrade(request("GET", "/missing.js"), .ignored))
        XCTAssertTrue(isAccepted(responder.upgrade(request("GET", "/rfb", headers: socketHeaders), .ignored)))
    }

    func testTheSocketIsJudgedOnHostOriginAndToken() {
        let responder = responder(allowedOrigins: ["https://phone.tailnet.ts.net"])
        var headers = socketHeaders
        headers["host"] = "attacker.example"
        XCTAssertEqual(refusedStatus(responder.upgrade(request("GET", "/rfb", headers: headers), .ignored)), 403)
        headers = socketHeaders
        headers["origin"] = "http://attacker.example"
        XCTAssertEqual(refusedStatus(responder.upgrade(request("GET", "/rfb", headers: headers), .ignored)), 403)
        headers["origin"] = nil
        XCTAssertEqual(refusedStatus(responder.upgrade(request("GET", "/rfb", headers: headers), .ignored)), 403)
        headers = socketHeaders
        headers["sec-websocket-protocol"] = "mirroir.rfb, mirroir.token.\(String(repeating: "00", count: 32))"
        XCTAssertEqual(refusedStatus(responder.upgrade(request("GET", "/rfb", headers: headers), .ignored)), 401)
        headers = socketHeaders
        headers["upgrade"] = nil
        XCTAssertEqual(refusedStatus(responder.upgrade(request("GET", "/rfb", headers: headers), .ignored)), 400)
        headers = socketHeaders
        headers["host"] = "phone.tailnet.ts.net"
        headers["origin"] = "https://phone.tailnet.ts.net"
        XCTAssertTrue(isAccepted(responder.upgrade(request("GET", "/rfb", headers: headers), .ignored)))
    }

    func testTheEndpointIsReadOnEveryRequest() {
        let current = ViewerEndpointPort(port)
        let access = ViewerFixtures.access(admitting: token)
        let gate = AccessGate(credential: .viewer(access))
        let responder = ViewerHTTPRoutes.loopbackResponder(
            endpoint: { ViewerEndpointConfig(port: current.value, gate: gate, allowedOrigins: []) },
            access: access, hub: hub, assets: ["/": page])
        XCTAssertNil(responder.refuse(request("GET", "/"), .ignored))
        current.value = port + 1
        XCTAssertEqual(responder.refuse(request("GET", "/"), .ignored)?.status, 403)
    }

    func testHandOffMapsEachVerdict() {
        let refused = ViewerHTTPRoutes.handOff(.refuse(.text(401, "no")), hub: hub, logLabel: "test") {
            var response = $0
            response.headers["X-Wrapped"] = "yes"
            return response
        }
        guard case .refused(let response)? = refused else { return XCTFail("\(String(describing: refused))") }
        XCTAssertEqual(response.status, 401)
        XCTAssertEqual(response.headers["X-Wrapped"], "yes", "the listener's wrap reaches the refusal")
        XCTAssertNil(ViewerHTTPRoutes.handOff(.serve, hub: hub, logLabel: "test"))
        XCTAssertTrue(isAccepted(ViewerHTTPRoutes.handOff(.upgrade(acceptKey: "k"), hub: hub, logLabel: "test",
                                                          withoutToken: .browser(isStillLetIn: { true }))))
        XCTAssertFalse(isAccepted(ViewerHTTPRoutes.handOff(.upgrade(acceptKey: "k"), hub: hub, logLabel: "test")),
                       "where every session has a token, one without is never taken for the owner")
    }
}

/// A port a test changes between requests, read from the responder's queue.
private final class ViewerEndpointPort: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: UInt16

    init(_ port: UInt16) { stored = port }

    var value: UInt16 {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
