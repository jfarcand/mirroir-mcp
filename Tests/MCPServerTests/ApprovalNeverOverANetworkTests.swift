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
// ABOUTME: Over a network, an approval needs the code the Mac showed, posted to the request's page by the browser that
// ABOUTME: opened it, while the owner waits. Every other path of every listener, the VNC port and a real tunnel are tried.

import Network
import XCTest
@testable import HelperLib
@testable import mirroir_mcp

/// One request waits for its code while `auth approve` waits. The one way a
/// network completes it is a form with the code the Mac shows, posted to
/// the request's own page, with the cookie of the browser that opened it.
/// Each test sends the code and the request's handle every other way a
/// network can carry them, and then checks that the request still waits,
/// unapproved, with none of its tries used. The lists of paths are written
/// here and must equal what each listener publishes, so a new route fails
/// `testEveryPublishedPathWasTried` until it is tried too.
final class ApprovalNeverOverANetworkTests: XCTestCase {

    // MARK: - The paths tried, per listener

    private static let viewerFiles = ["/", "/viewer.css", "/app.js", "/rfb-wire.js", "/rfb-session.js", "/painter.js",
                                      "/input.js", "/oauth.js", "/access.js", "/mirroir-logo.svg"]
    static let publicPaths = [
        "/.well-known/oauth-authorization-server", "/.well-known/oauth-protected-resource",
        "/.well-known/oauth-protected-resource/mcp", "/.well-known/oauth-protected-resource/rfb",
        "/oauth/authorize", "/oauth/authorize/pending", "/oauth/register", "/oauth/revoke", "/oauth/token",
        "/mcp", "/viewer", "/rfb",
        "/share", "/share/code", "/watch", "/watch/socket", "/watch/state", "/owner/sharing",
        "/watch/guest.js", "/watch/guest.css", "/watch/painter.js", "/watch/rfb-session.js", "/watch/rfb-wire.js",
    ] + viewerFiles.map { "/viewer" + $0 }
    private static let loopbackMCPPaths = ["/mcp"]
    private static let loopbackViewerPaths = ["/rfb", "/connect"] + viewerFiles
    /// Paths no listener has, named as an approval route might be.
    static let noSuchPaths = [
        "/approve", "/approval", "/oauth/approve", "/oauth/confirm", "/oauth/authorize/approve",
        "/oauth/authorize/pending/approve", "/oauth/approval", "/auth/approve", "/mcp/approve", "/viewer/approve",
    ]

    static let publicHost = "phone.example.com"
    private static let viewerPort: UInt16 = 8_766
    /// The cookie of the browser `setUp` opens the waiting request in.
    static let browserCookie = "\(ApprovalCookie.name)=\(ApprovalDeskHarness.browser)"

    private var fixture: OAuthTestServer!
    private var loop: SerialJobLoop!
    private var hub: ViewerHub!
    private let sharing = GuestRoutesHarness.Shares()
    var accessToken = ""
    private let serveToken = ServeToken.generate()

    private var waiter: ApprovalDesk.WaiterID!
    var handle = ""
    var code = ""
    /// The grants before any request is tried: the one of the client approved in `setUp`.
    private var grantsBefore: [String] = []

    override func setUpWithError() throws {
        fixture = try OAuthTestServer()
        // A client the owner already approved: its token passes every gate a request can pass.
        let tokens = try OAuthTestServer.json(fixture.exchange(try fixture.code()))
        accessToken = try XCTUnwrap(tokens["access_token"] as? String)
        let jobs = SerialJobLoop()
        loop = jobs
        Thread { jobs.runUntilClosed() }.start()
        hub = ViewerFixtures.hub(stream: FedFrameStream(), caller: RecordingToolCaller())

        fixture.approvals.bytes.script(["WDJBMJKL"])
        waiter = try fixture.approvals.enter()
        handle = try fixture.approvals.open(from: "198.51.100.77")
        code = try fixture.approvals.code(of: handle)
        grantsBefore = fixture.context.grants.all().map(\.grantID).sorted()
    }

    override func tearDown() {
        loop?.close()
        sharing.remove()
        fixture = nil
    }

    // MARK: - The listeners

    private func server() -> MCPServer {
        MCPServer(policy: PermissionPolicy(skipPermissions: false, config: nil), transport: .http,
                  extensions: [OAuthMetadata.clientCredentialsExtension])
    }

    func publicRoutes() throws -> PublicRoutes {
        let mcp = MCPHTTPEndpoint.Config(gate: try XCTUnwrap(fixture.server.gate(for: fixture.mcp)), allowedOrigins: [])
        let guests = try sharing.routes(hub: hub)
        return PublicRoutes(
            publicURL: try PublicURL(OAuthTestServer.issuer), authorization: fixture.server, mcp: mcp,
            mcpReply: ServeCommand.mcpReply(for: server(), endpoint: mcp, on: loop),
            viewer: PublicViewerRoutes(hub: hub, gate: try XCTUnwrap(fixture.server.gate(for: fixture.rfb))),
            guests: guests, owner: try sharing.owner(hasPicture: true))
    }

    private func loopbackMCP() -> HTTPResponder {
        ServeCommand.responder(
            for: server(), endpoint: MCPHTTPEndpoint.Config(gate: AccessGate(credential: .serveToken(serveToken)),
                                                            allowedOrigins: []), on: loop)
    }

    private func loopbackViewer() -> HTTPResponder {
        let access = ViewerFixtures.access(admitting: serveToken)
        let config = ViewerEndpointConfig(port: Self.viewerPort, gate: AccessGate(credential: .viewer(access)),
                                          allowedOrigins: [])
        return ViewerHTTPRoutes.loopbackResponder(endpoint: { config }, access: access, hub: hub, assets: ViewerAssets.files)
    }

    private func listeners() throws
        -> [(name: String, responder: HTTPResponder, paths: [String], host: String, credential: String)] {
        [
            ("public", PublicListenerRouter.responder(try publicRoutes()), Self.publicPaths, Self.publicHost,
             accessToken),
            ("loopback MCP", loopbackMCP(), Self.loopbackMCPPaths, "127.0.0.1:8765", serveToken),
            ("loopback viewer", loopbackViewer(), Self.loopbackViewerPaths, "127.0.0.1:\(Self.viewerPort)", serveToken),
        ]
    }

    // MARK: - The attempts

    /// The names an approval might be passed under, each with the code or the handle.
    var members: [String: String] {
        [OAuthPages.codeField: code, "approval_code": ApprovalCode.display(code), "user_code": code, "typed": code,
         "confirm": code, "approve": code, "action": "approve", OAuthApprovalEndpoint.handleParameter: handle,
         "handle": handle, "waiter": "1"]
    }

    /// Every request tried on `path`: both methods; the code and the handle in the path, the
    /// query, a form, a JSON body, the approval socket's own lines, and headers; each with and
    /// without the credential that passes the listener's gate. With `cookie`, each carries the
    /// cookie of the browser that opened the request; without it, only cookies of other names.
    private func attempts(on path: String, host: String, credential: String, cookie: Bool) throws -> [HTTPRequest] {
        let form = Data(OAuthTestServer.form(members).utf8)
        let json = try JSONSerialization.data(withJSONObject: members)
        let rpc = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": "approve", "arguments": members],
        ] as [String: Any])
        let socketLines = try JSONEncoder().encode(ApprovalRequest.wait) + Data("\n".utf8)
            + Data(#"{"confirm":{"typed":"\#(code)"}}"#.utf8) + Data("\n".utf8)
        let bodies: [(type: String, body: Data)] = [
            (OAuthHTTP.formMediaType, form), ("application/json", json), ("application/json", rpc),
            ("application/json", socketLines), ("text/plain", Data(code.utf8)),
        ]
        let cookies = "\(cookie ? Self.browserCookie + "; " : "")code=\(code); request=\(handle)"
        let extra = ["x-approval-code": code, "x-mirroir-approve": handle, "cookie": cookies,
                     "origin": OAuthTestServer.issuer, "sec-fetch-mode": "navigate", "sec-fetch-dest": "document"]
        var requests: [HTTPRequest] = []
        for target in [path, path + "/" + code, path + "/" + handle] {
            for authorization in ["Bearer \(credential)", "Bearer \(code)", nil] {
                var headers = ["host": host, "accept": "application/json, text/event-stream"]
                headers["authorization"] = authorization
                requests.append(HTTPRequest(method: "GET", path: target, query: OAuthTestServer.form(members),
                                            headers: headers.merging(extra) { given, _ in given }, body: Data()))
                // With the cookie, a form posted to the request's own page is the approval itself,
                // pinned on its own below; every other body and path is tried here.
                for (type, body) in bodies where !(cookie && target == OAuthMetadata.approvalPath) {
                    var posted = headers.merging(extra) { given, _ in given }
                    posted["content-type"] = type
                    posted["content-length"] = String(body.count)
                    requests.append(HTTPRequest(method: "POST", path: target, query: OAuthTestServer.form(members),
                                                headers: posted, body: body))
                }
            }
        }
        return requests
    }

    /// Answer `request` as a listener does: the protocol switch first, then
    /// the head, then the whole request. Returns the status, 101 for a switch that was taken,
    /// after checking that the answer itself gives the application nothing.
    @discardableResult
    private func drive(_ responder: HTTPResponder, _ request: HTTPRequest,
                       file: StaticString = #filePath, line: UInt = #line) -> Int {
        answer(responder, request, file: file, line: line).status
    }

    /// As `drive`, returning the whole answer.
    private func answer(_ responder: HTTPResponder, _ request: HTTPRequest,
                        file: StaticString = #filePath, line: UInt = #line) -> HTTPResponse {
        let answer: HTTPResponse
        switch responder.upgrade(request, .ignored) {
        case .refused(let response): answer = response
        case .accepted: return HTTPResponse(status: 101, headers: [:], body: Data())
        case nil:
            let head = HTTPRequest(method: request.method, path: request.path, query: request.query,
                                   headers: request.headers, body: Data())
            if let refusal = responder.refuse(head, .ignored) {
                answer = refusal
            } else if case .whole(let response) = responder.respond(request, RecordingExchangeChannel()) {
                answer = response
            } else {
                return HTTPResponse(status: 200, headers: [:], body: Data())
            }
        }
        if let location = answer.headers.first(where: { $0.key.lowercased() == "location" })?.value {
            XCTAssertFalse(Self.givesTheApplicationSomething(location),
                           "\(request.method) \(request.path) was answered with a redirect to the application",
                           file: file, line: line)
        }
        return answer
    }

    /// Whether a redirect carries an authorization code, or goes back to the
    /// application with anything but the refusal a dropped request answers with.
    static func givesTheApplicationSomething(_ location: String) -> Bool {
        if location.range(of: "[?&]code=", options: .regularExpression) != nil { return true }
        guard location.lowercased().hasPrefix(OAuthTestServer.redirectURI.lowercased()) else { return false }
        let query = URLComponents(string: location)?.percentEncodedQuery ?? ""
        let returned = (try? URLFormCodec.decode(query)) ?? [:]
        return returned["error"] != "access_denied"
    }

    /// The one request still waits, nothing is approved, and none of its tries was used.
    func assertNothingWasApproved(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(fixture.approvals.triesLeft(handle), TimingConstants.oauthApprovalMaxWrongCodes,
                       "the waiting request was answered, dropped, or counted a wrong code", file: file, line: line)
        XCTAssertEqual(fixture.approvals.desk.owner.pending().count, 1, "no request was opened either",
                       file: file, line: line)
        XCTAssertEqual(fixture.context.grants.all().map(\.grantID).sorted(), grantsBefore, "a grant was made",
                       file: file, line: line)
    }

    /// The form the request's page posts, with `typed`, as the public listener receives it.
    private func posted(_ typed: String, cookie: String? = browserCookie, origin: String = OAuthTestServer.issuer,
                        type: String = OAuthHTTP.formMediaType) -> HTTPRequest {
        let body = Data(OAuthTestServer.form([OAuthPages.codeField: typed]).utf8)
        var headers = ["host": Self.publicHost, "content-type": type, "content-length": String(body.count),
                       "origin": origin, "sec-fetch-mode": "navigate", "sec-fetch-dest": "document"]
        headers["cookie"] = cookie
        return HTTPRequest(method: "POST", path: OAuthMetadata.approvalPath,
                           query: OAuthTestServer.form([OAuthApprovalEndpoint.handleParameter: handle]),
                           headers: headers, body: body)
    }

    // MARK: - Tests

    func testEveryPublishedPathWasTried() throws {
        XCTAssertEqual(Self.publicPaths.sorted(), PublicListenerRouter.servedPaths(try publicRoutes()),
                       "the public listener has a path this file does not try")
        XCTAssertEqual(Self.loopbackMCPPaths, ServeCommand.loopbackPaths)
        XCTAssertEqual(Self.loopbackViewerPaths.sorted(), ViewerHTTPRoutes.loopbackPaths(assets: ViewerAssets.files))
        // What each listener publishes is what it answers: a path outside its list is not found.
        let publicResponder = PublicListenerRouter.responder(try publicRoutes())
        for path in Self.noSuchPaths {
            let request = HTTPRequest(method: "GET", path: path, headers: ["host": Self.publicHost], body: Data())
            XCTAssertEqual(drive(publicResponder, request), 404, path)
            XCTAssertEqual(drive(loopbackMCP(), HTTPRequest(method: "POST", path: path,
                                                            headers: ["host": "127.0.0.1:8765"], body: Data())),
                           404, path)
            let viewer = HTTPRequest(method: "GET", path: path, headers: ["host": "127.0.0.1:\(Self.viewerPort)"],
                                     body: Data())
            XCTAssertEqual(drive(loopbackViewer(), viewer), 404, path)
        }
    }

    func testWithoutTheBrowsersCookieTheRightCodeApprovesNothingAnywhere() throws {
        var tried = 0
        var statuses = Set<Int>()
        for listener in try listeners() {
            for path in listener.paths + Self.noSuchPaths {
                for request in try attempts(on: path, host: listener.host, credential: listener.credential,
                                            cookie: false) {
                    statuses.insert(drive(listener.responder, request))
                    tried += 1
                }
            }
            assertNothingWasApproved()
        }
        XCTAssertGreaterThan(tried, 1_000)
        XCTAssertTrue(statuses.contains(200), "some requests were answered, so the listeners were reached: \(statuses)")
        XCTAssertTrue(statuses.contains(404), "the request's page told a browser without its cookie nothing")
        XCTAssertFalse(statuses.contains(101), "no request with a code opened a socket")
    }

    func testWithTheBrowsersCookieOnlyAFormPostedToThePageTakesACode() throws {
        var tried = 0
        var statuses = Set<Int>()
        for listener in try listeners() {
            for path in listener.paths + Self.noSuchPaths {
                for request in try attempts(on: path, host: listener.host, credential: listener.credential,
                                            cookie: true) {
                    statuses.insert(drive(listener.responder, request))
                    tried += 1
                }
            }
            assertNothingWasApproved()
        }
        XCTAssertGreaterThan(tried, 1_000)
        XCTAssertTrue(statuses.contains(200))
        XCTAssertFalse(statuses.contains(101))
        // The page itself, loaded with the code in its query, shows the form and takes nothing.
        let page = fixture.get(OAuthMetadata.approvalPath, query: members)
        XCTAssertEqual(page.status, 200)
        XCTAssertTrue(ApprovalPageText.asksForACode(String(decoding: page.body, as: UTF8.self)))
        assertNothingWasApproved()
    }

    func testOnThePageAWrongCodeIsCountedAndOnlyTheMacsCodeFromThisOriginApproves() throws {
        let changes = Collected<ApprovalDesk.Change>()
        fixture.approvals.desk.owner.onChange { changes.add($0) }
        let responder = PublicListenerRouter.responder(try publicRoutes())

        XCTAssertEqual(drive(responder, posted("QQQQ-QQQQ")), 400)
        XCTAssertEqual(fixture.approvals.triesLeft(handle), TimingConstants.oauthApprovalMaxWrongCodes - 1,
                       "a wrong code from the browser that opened the request is counted")
        XCTAssertEqual(drive(responder, posted(code, origin: "https://evil.example")), 403)
        XCTAssertEqual(drive(responder, posted(code, type: "application/json")), 400)
        XCTAssertEqual(drive(responder, posted(code, cookie: nil)), 404)
        XCTAssertEqual(drive(responder, posted(code, cookie: "\(ApprovalCookie.name)=\(HostCookie.freshValue())")), 404,
                       "another browser's cookie")
        XCTAssertEqual(fixture.approvals.triesLeft(handle), TimingConstants.oauthApprovalMaxWrongCodes - 1,
                       "none of those was judged")
        XCTAssertEqual(changes.values, [])

        let taken = answer(responder, posted(code))
        XCTAssertEqual(taken.status, 200)
        XCTAssertTrue(ApprovalPageText.continues(String(decoding: taken.body, as: UTF8.self)))
        XCTAssertEqual(changes.values, [.approved(waiter, clientName: "Example App", nameIsVerified: false, returnsTo: "app.example.com", address: "198.51.100.77")],
                       "the owner's terminal is told which request was approved")
        XCTAssertNil(fixture.approvals.triesLeft(handle), "the request no longer waits")
    }

    func testTheMacsCodeWithNobodyWaitingOnTheMacIsRefused() throws {
        fixture.approvals.desk.owner.leave(waiter)
        let responder = PublicListenerRouter.responder(try publicRoutes())
        let sent = answer(responder, posted(code))
        XCTAssertEqual(sent.status, 400, "with nobody waiting the Mac's code is not this request's answer")
        XCTAssertTrue(ApprovalPageText.asksForACode(String(decoding: sent.body, as: UTF8.self)))
        let collected = answer(responder, HTTPRequest(
            method: "GET", path: OAuthMetadata.approvalPath,
            query: OAuthTestServer.form([OAuthApprovalEndpoint.handleParameter: handle]),
            headers: ["host": Self.publicHost, "cookie": Self.browserCookie], body: Data()))
        XCTAssertEqual(collected.status, 200, "the request still waits for a code typed while the owner waits")
        XCTAssertNil(collected.headers["Location"])
        XCTAssertEqual(fixture.context.grants.all().map(\.grantID).sorted(), grantsBefore)
    }

    func testEveryOtherMethodOfThePageAndOfAuthorizeIsRefused() throws {
        let responder = PublicListenerRouter.responder(try publicRoutes())
        for method in ["PUT", "DELETE", "PATCH", "OPTIONS"] {
            let request = posted(code)
            let other = HTTPRequest(method: method, path: request.path, query: request.query,
                                    headers: request.headers, body: request.body)
            XCTAssertEqual(drive(responder, other), 405, method)
        }
        for method in ["POST", "PUT", "DELETE", "PATCH"] {
            let request = posted(code)
            let other = HTTPRequest(method: method, path: OAuthMetadata.authorizePath, query: request.query,
                                    headers: request.headers, body: request.body)
            XCTAssertEqual(drive(responder, other), 405, method)
        }
        assertNothingWasApproved()
    }

    func testTheVNCPortAndTheViewerSocketDoNotApprove() throws {
        let vnc = RFBTCPListener(port: 0, password: ViewerFixtures.password, hub: hub) { _ in }
        try vnc.start()
        defer { vnc.stop() }
        let port = try XCTUnwrap(vnc.boundPort)
        let lines = try JSONEncoder().encode(ApprovalRequest.wait) + Data("\n".utf8)
            + Data(#"{"confirm":{"typed":"\#(code)"}}"#.utf8) + Data("\n".utf8)
        for bytes in [Array(code.utf8), Array(handle.utf8), Array(lines), Array("RFB 003.008\n\(code)\n".utf8)] {
            let client = try SocketClient(port: port, timeoutSeconds: 1)
            _ = try? client.read(12)
            client.send(bytes)
            _ = try? client.read(1)
        }
        assertNothingWasApproved()

        // The WebSocket: the code where the access token goes, on both listeners that have `/rfb`.
        let sockets: [(HTTPResponder, host: String, origin: String)] = [
            (PublicListenerRouter.responder(try publicRoutes()), Self.publicHost, OAuthTestServer.issuer),
            (loopbackViewer(), "127.0.0.1:\(Self.viewerPort)", "http://127.0.0.1:\(Self.viewerPort)"),
        ]
        for (responder, host, origin) in sockets {
            for token in [code, handle, ApprovalCode.display(code)] {
                let request = HTTPRequest(method: "GET", path: ViewerUpgradeCheck.socketPath, headers: [
                    "host": host, "origin": origin, "upgrade": "websocket", "connection": "Upgrade",
                    "sec-websocket-version": "13", "sec-websocket-key": "dGhlIHNhbXBsZSBub25jZQ==",
                    "sec-websocket-protocol": "\(ViewerUpgradeCheck.protocolName), \(ViewerUpgradeCheck.tokenPrefix)\(token)",
                ], body: Data())
                XCTAssertEqual(drive(responder, request), 401, "\(host) \(token)")
            }
        }
        assertNothingWasApproved()
    }
}
