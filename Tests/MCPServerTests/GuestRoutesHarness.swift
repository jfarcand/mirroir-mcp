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
// ABOUTME: The guests' routes behind the public listener's responder, over real shares in a directory of their own.
// ABOUTME: Requests are built as a browser sends them; a test takes one header away or changes it.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class GuestRoutesHarness {

    /// The shares and who signs in, apart from any listener.
    final class Shares {
        let directory = SharingDirectory()
        private(set) var engine: SharingEngine?
        private(set) var signIn: OwnerSignIn?

        func routes(hub: ViewerHub?) throws -> GuestRoutes {
            let engine = try self.engine ?? SharingEngine(directory: directory.path, isServe: true)
            let signIn = self.signIn ?? OwnerSignIn(store: OwnerBrowserStore(directory: directory.path), changed: {})
            (self.engine, self.signIn) = (engine, signIn)
            if let hub { engine.watch(hub) }
            return GuestRoutes(publicURL: try PublicURL(OAuthTestServer.issuer), engine: engine, owner: signIn.browser,
                               hub: hub, relayed: nil)
        }

        /// The owner's page on the same shares; `routes` comes first.
        func owner(hasPicture: Bool, relayURL: String? = "https://relay.example.com") throws -> OwnerRoutes {
            OwnerRoutes(publicURL: try PublicURL(OAuthTestServer.issuer), engine: try XCTUnwrap(engine),
                        signIn: try XCTUnwrap(signIn).browser,
                        mac: OwnerMac(name: "Studio Mac", relay: relayURL.map(OwnerMac.Relay.init(url:))), hasPicture: hasPicture)
        }

        func remove() { try? directory.remove() }
    }

    static let host = "phone.example.com"
    static let origin = OAuthTestServer.issuer

    let shares = Shares()
    let stream = FedFrameStream()
    let hub: ViewerHub?
    let guests: GuestRoutes
    let engine: SharingEngine
    let signIn: OwnerSignIn
    let fixture: OAuthTestServer
    let responder: HTTPResponder
    /// Requests the listener was told proved who sent them.
    let reports = Collected<Bool>()

    init(hasPicture: Bool = true, maxClients: Int = TimingConstants.viewerMaxClients) throws {
        fixture = try OAuthTestServer()
        hub = hasPicture ? ViewerHub(stream: stream, bridge: LockedWindowBridge(), caller: RecordingToolCaller(),
                                     dragMode: .handback, pasteboard: MemoryPasteboard(), maxClients: maxClients,
                                     pollInterval: .milliseconds(50), makeEncoder: { ScriptedVideoEncoder(output: $0) }) : nil
        stream.publish(try ViewerFixtures.frame(sequence: 1))
        guests = try shares.routes(hub: hub)
        engine = try XCTUnwrap(shares.engine)
        signIn = try XCTUnwrap(shares.signIn)
        let mcp = MCPHTTPEndpoint.Config(gate: try XCTUnwrap(fixture.server.gate(for: fixture.mcp)), allowedOrigins: [])
        responder = PublicListenerRouter.responder(PublicRoutes(
            publicURL: try PublicURL(Self.origin), authorization: fixture.server, mcp: mcp,
            mcpReply: { _, _ in .whole(.text(200, "mcp")) }, viewer: nil, guests: guests,
            owner: try shares.owner(hasPicture: hasPicture)))
    }

    func remove() { shares.remove() }

    // MARK: - A browser

    /// Cookies of one browser, by name.
    struct Browser {
        var cookies: [String: String] = [:]
        var agent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) Version/18.7 Mobile/15E148 Safari/604.1"
        var address = "192.0.2.61"

        /// Keep what `response` sets, as a browser does.
        mutating func keep(_ response: HTTPResponse) {
            for cookie in response.cookies {
                let pair = cookie.prefix { $0 != ";" }.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                cookies[String(pair[0])] = pair[1].isEmpty ? nil : String(pair[1])
            }
        }
    }

    enum Kind { case load, form, fetch, socket }

    static func headers(_ kind: Kind, _ browser: Browser) -> [String: String] {
        var headers = ["host": host, "user-agent": browser.agent]
        if !browser.cookies.isEmpty {
            headers["cookie"] = browser.cookies.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "; ")
        }
        switch kind {
        case .load:
            headers.merge(["sec-fetch-mode": "navigate", "sec-fetch-dest": "document", "sec-fetch-site": "none"]) { $1 }
        case .form:
            headers.merge(["sec-fetch-mode": "navigate", "sec-fetch-dest": "document", "sec-fetch-site": "same-origin",
                           "origin": origin, "content-type": OAuthHTTP.formMediaType]) { $1 }
        case .fetch:
            headers.merge(["sec-fetch-mode": "cors", "sec-fetch-dest": "empty", "sec-fetch-site": "same-origin"]) { $1 }
        case .socket:
            headers.merge(["origin": origin, "upgrade": "websocket", "connection": "Upgrade",
                           "sec-websocket-version": "13", "sec-websocket-key": "dGhlIHNhbXBsZSBub25jZQ==",
                           "sec-websocket-protocol": ViewerUpgradeCheck.protocolName]) { $1 }
        }
        return headers
    }

    /// What the listener answers: 101 for a socket it takes.
    func send(_ method: String, _ target: String, _ kind: Kind, _ browser: Browser = Browser(), form: [String: String] = [:],
              changing changes: [String: String?] = [:]) -> HTTPResponse {
        var headers = Self.headers(kind, browser)
        for (name, value) in changes { headers[name] = value }
        let body = method == "POST" ? Data(OAuthTestServer.form(form).utf8) : Data()
        if !body.isEmpty { headers["content-length"] = String(body.count) }
        let parts = target.split(separator: "?", maxSplits: 1).map(String.init)
        let request = HTTPRequest(method: method, path: parts[0], query: parts.count > 1 ? parts[1] : "",
                                  headers: headers, body: body)
        let report = HTTPAuthenticationReport { [reports] in reports.add(true) }
        switch responder.upgrade(request, report) {
        case .refused(let response)?: return response
        case .accepted?: return HTTPResponse(status: 101)
        case nil: break
        }
        if let refusal = responder.refuse(request, report) { return refusal }
        guard case .whole(let response) = responder.respond(request, RecordingExchangeChannel(from: browser.address)) else {
            return HTTPResponse(status: 0)
        }
        return response
    }

    // MARK: - The usual steps

    func share(_ name: String) throws -> (id: ShareID, link: String) {
        let made = try engine.share(with: name, lasting: 3_600)
        return (made.share.id, GuestPath.link(token: made.token))
    }

    /// The code the owner reads out for `share`, with its window open. Returns what closes it.
    func code(of share: ShareID) throws -> (code: String, close: () -> Void) {
        let window = engine.desk.open(share)
        return (try XCTUnwrap(engine.desk.shown(in: window)).code, { [engine] in engine.desk.close(window) })
    }

    /// Open `link` in `browser`, press Continue, and type the code.
    func letIn(_ browser: inout Browser, to share: (id: ShareID, link: String)) throws {
        browser.keep(send("POST", share.link, .form, browser))
        let owner = try code(of: share.id)
        defer { owner.close() }
        let answer = send("POST", GuestPath.code, .form, browser, form: ["code": owner.code])
        XCTAssertEqual(answer.headers["Location"], GuestPath.watch)
        browser.keep(answer)
    }

    func guest(_ browser: Browser) throws -> GuestIdentity {
        guard case .guest(let guest, _, _) = engine.visitor(presenting: browser.cookies[SharingCookies.guest.name]) else {
            throw ApprovalSocketError.malformed
        }
        return guest
    }

    /// Connect `browser` to the picture, as the accepted socket does.
    func watch(_ browser: Browser, page: String? = nil) throws -> InMemoryTransport {
        let transport = InMemoryTransport()
        try RFBClientSession(hub: try XCTUnwrap(hub), transport: transport, auth: .preAuthenticatedToken, kind: "guest",
                             throttle: nil, principal: .guest(engine.watcher(for: try guest(browser), from: nil, page: page)))
            .start()
        XCTAssertTrue(transport.waitStarted())
        return transport
    }

    static func text(_ response: HTTPResponse) -> String { String(decoding: response.body, as: UTF8.self) }

    /// The page's heading.
    static func heading(_ response: HTTPResponse) -> String {
        let text = text(response)
        guard let start = text.range(of: "<h1>"), let end = text.range(of: "</h1>") else { return "" }
        return String(text[start.upperBound..<end.lowerBound])
    }
}
