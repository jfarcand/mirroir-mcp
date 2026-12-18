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
// ABOUTME: A stored request belongs to the browser that opened it: its page, its code and its answer need that browser's cookie.
// ABOUTME: And no request, from any address, takes the place of one that waits.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class ApprovalBrowserBindingTests: XCTestCase {

    private static let claudeClient = "https://claude.ai/oauth/mcp-oauth-client-metadata"
    private static let claudeCallback = "https://claude.ai/api/mcp/auth_callback"
    private static let navigation = ["sec-fetch-mode": "navigate", "sec-fetch-dest": "document",
                                     "sec-fetch-site": "cross-site"]
    private static let stranger = PeerAddress(host: "198.51.100.66")
    private static let ownerBrowser = PeerAddress(host: "203.0.113.50")

    /// The `name=value` a browser sends back for the cookie `response` sets.
    private func cookie(set response: HTTPResponse, file: StaticString = #filePath,
                        line: UInt = #line) throws -> String {
        let header = try XCTUnwrap(response.headers["Set-Cookie"], "the answer sets no cookie", file: file, line: line)
        return String(header.prefix { $0 != ";" })
    }

    /// GET `path` as a browser that sends exactly `cookie`, or none: not as the tests' usual browser.
    private func ask(_ fixture: OAuthTestServer, _ path: String, query: [String: String], cookie: String? = nil,
                     peer: PeerAddress) -> HTTPResponse {
        var headers = Self.navigation
        headers["cookie"] = cookie
        return fixture.server.respond(
            to: HTTPRequest(method: "GET", path: path, query: OAuthTestServer.form(query), headers: headers,
                            body: Data()), peer: peer)
    }

    private func authorize(_ fixture: OAuthTestServer, _ overrides: [String: String?] = [:], cookie: String? = nil,
                           peer: PeerAddress) -> HTTPResponse {
        ask(fixture, OAuthMetadata.authorizePath, query: OAuthTestServer.authorizeParameters(overrides),
            cookie: cookie, peer: peer)
    }

    private func page(_ fixture: OAuthTestServer, handle: String, cookie: String?,
                      peer: PeerAddress) -> HTTPResponse {
        ask(fixture, OAuthMetadata.approvalPath, query: [OAuthApprovalEndpoint.handleParameter: handle],
            cookie: cookie, peer: peer)
    }

    private func html(_ response: HTTPResponse) -> String { String(decoding: response.body, as: UTF8.self) }

    private func openAsClaude(_ fixture: OAuthTestServer, peer: PeerAddress,
                              cookie: String? = nil) throws -> HTTPResponse {
        try fixture.metadata.serve(["client_id": Self.claudeClient, "client_name": "Claude",
                                    "redirect_uris": [Self.claudeCallback]])
        return authorize(fixture, ["client_id": Self.claudeClient, "redirect_uri": Self.claudeCallback],
                         cookie: cookie, peer: peer)
    }

    // MARK: - The handle alone opens nothing

    /// POST `typed` to the page of `handle` as a browser that sends exactly `cookie`, or none.
    private func send(_ fixture: OAuthTestServer, _ typed: String, handle: String, cookie: String?,
                      peer: PeerAddress) -> HTTPResponse {
        var headers = ["content-type": OAuthHTTP.formMediaType, "origin": OAuthTestServer.issuer]
        headers["cookie"] = cookie
        return fixture.server.respond(
            to: HTTPRequest(method: "POST", path: OAuthMetadata.approvalPath,
                            query: OAuthTestServer.form([OAuthApprovalEndpoint.handleParameter: handle]),
                            headers: headers, body: Data(OAuthTestServer.form([OAuthPages.codeField: typed]).utf8)),
            peer: peer)
    }

    func testAnotherBrowserSentToAStrangersPageSeesNothingOfIt() throws {
        let fixture = try OAuthTestServer()
        _ = try fixture.approvals.enter()
        let opened = try openAsClaude(fixture, peer: Self.stranger)
        let handle = try XCTUnwrap(OAuthTestServer.handle(in: opened))

        let shown = page(fixture, handle: handle, cookie: nil, peer: Self.ownerBrowser)

        XCTAssertEqual(shown.status, 404, "a browser that did not open the request is shown nothing of it")
        XCTAssertFalse(ApprovalPageText.asksForACode(html(shown)))
        XCTAssertFalse(html(shown).contains("claude.ai"))
    }

    func testAStrangersOwnPageShowsNoCodeSoOnlyTheOwnerReadingItOutCouldApproveIt() throws {
        let fixture = try OAuthTestServer()
        _ = try fixture.approvals.enter()
        let opened = try openAsClaude(fixture, peer: Self.stranger)
        let handle = try XCTUnwrap(OAuthTestServer.handle(in: opened))
        let strangersCookie = try cookie(set: opened)
        let code = try fixture.approvals.newestCode()

        let strangersPage = html(page(fixture, handle: handle, cookie: strangersCookie, peer: Self.stranger))
        XCTAssertTrue(ApprovalPageText.asksForACode(strangersPage))
        XCTAssertFalse(strangersPage.contains(code) || strangersPage.contains(code.replacingOccurrences(of: "-", with: "")),
                       "the stranger's page gives the stranger nothing to read out to the owner")
        XCTAssertEqual(fixture.approvals.desk.owner.pending().map(\.address), [Self.stranger.host],
                       "the Mac lists the stranger's request, with where it came from")
        for _ in 0..<TimingConstants.oauthApprovalMaxWrongCodes {
            _ = send(fixture, "QQQQQQQQ", handle: handle, cookie: strangersCookie, peer: Self.stranger)
        }
        XCTAssertEqual(fixture.approvals.desk.owner.pending(), [], "guessing refuses the request")
        let answered = page(fixture, handle: handle, cookie: strangersCookie, peer: Self.stranger)
        XCTAssertEqual(answered.status, 200)
        XCTAssertNil(answered.headers["Location"], "a refused request of a client not fetched yet gets a page")
        XCTAssertTrue(html(answered).contains("<h1>Denied</h1>"))
    }

    func testAStrangerCannotSendTheCodeOrCollectWhatAnotherBrowserOpened() throws {
        let fixture = try OAuthTestServer()
        _ = try fixture.approvals.enter()
        let opened = try openAsClaude(fixture, peer: Self.ownerBrowser)
        let handle = try XCTUnwrap(OAuthTestServer.handle(in: opened))
        let cookie = try cookie(set: opened)
        let code = try fixture.approvals.newestCode()
        let forged = "\(cookie.prefix { $0 != "=" })=\(String(repeating: "A", count: 43))"

        // The stranger learned the handle and the code, and sends it with no cookie, then with one of its own making.
        for sent in [nil, forged] {
            XCTAssertEqual(send(fixture, code, handle: handle, cookie: sent, peer: Self.stranger).status, 404)
        }
        let owners = String(cookie.drop { $0 != "=" }.dropFirst())
        guard case .pending(_, let triesLeft) = fixture.approvals.desk.browser.outcome(handle: handle, browser: owners) else {
            return XCTFail("the stranger's code was taken")
        }
        XCTAssertEqual(triesLeft, TimingConstants.oauthApprovalMaxWrongCodes, "and none of the owner's tries was used")
        let shown = send(fixture, code, handle: handle, cookie: cookie, peer: Self.ownerBrowser)
        XCTAssertTrue(ApprovalPageText.continues(html(shown)), "the browser that opened it is heard")

        for sent in [nil, forged] {
            let stolen = page(fixture, handle: handle, cookie: sent, peer: Self.stranger)
            XCTAssertEqual(stolen.status, 404)
            XCTAssertNil(stolen.headers["Location"])
        }

        // The answer is still there for the browser that opened the request.
        let collected = page(fixture, handle: handle, cookie: cookie, peer: Self.ownerBrowser)
        XCTAssertEqual(collected.status, 303)
        XCTAssertNotNil(try OAuthTestServer.redirectParameters(collected)["code"])
    }

    func testTheCookieIsHostOnlySecureUnreadableByScriptAndSentOnANavigation() throws {
        let fixture = try OAuthTestServer()
        _ = try fixture.approvals.enter()
        let opened = authorize(fixture, peer: Self.ownerBrowser)
        let header = try XCTUnwrap(opened.headers["Set-Cookie"])
        let parts = header.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }

        XCTAssertTrue(parts[0].hasPrefix("__Host-"), header)
        XCTAssertEqual(Set(parts.dropFirst()),
                       ["Path=/", "Secure", "HttpOnly", "SameSite=Lax",
                        "Max-Age=\(TimingConstants.oauthApprovalLifetimeSeconds + TimingConstants.oauthApprovalCollectDroppedSeconds)"])
        let value = parts[0].drop { $0 != "=" }.dropFirst()
        XCTAssertEqual(value.count, 43, "32 random bytes in base64url")
        XCTAssertFalse(opened.headers["Location"]?.contains(value) ?? true, "the address never holds the cookie")
    }

    func testNoCookieIsSetWhenNothingIsStored() throws {
        let fixture = try OAuthTestServer()
        let failed = authorize(fixture, ["code_challenge": nil], peer: Self.ownerBrowser)
        XCTAssertNotEqual(failed.status, 303)
        XCTAssertNil(failed.headers["Set-Cookie"])
    }

    func testASecondRequestOfTheSameBrowserKeepsTheFirstOnesPageAlive() throws {
        let fixture = try OAuthTestServer()
        _ = try fixture.approvals.enter()
        let first = authorize(fixture, peer: Self.ownerBrowser)
        let cookie = try cookie(set: first)
        let second = authorize(fixture, ["state": "second"], cookie: "other=1; \(cookie)", peer: Self.ownerBrowser)

        XCTAssertEqual(second.status, 303)
        XCTAssertEqual(try self.cookie(set: second), cookie, "the browser keeps the cookie it has")
        for opened in [first, second] {
            let handle = try XCTUnwrap(OAuthTestServer.handle(in: opened))
            XCTAssertEqual(page(fixture, handle: handle, cookie: cookie, peer: Self.ownerBrowser).status, 200)
        }
    }

    func testACookieThatIsNotOneThisMacSetIsReplaced() throws {
        let fixture = try OAuthTestServer()
        _ = try fixture.approvals.enter()
        let first = authorize(fixture, peer: Self.ownerBrowser)
        let cookie = try cookie(set: first)
        let name = String(cookie.prefix { $0 != "=" })
        for sent in ["\(name)=short", "\(name)=\(String(repeating: "!", count: 43))", "\(cookie); \(cookie)"] {
            let opened = authorize(fixture, ["state": "again"], cookie: sent,
                                   peer: PeerAddress(host: "192.0.2.\(sent.count % 200)"))
            XCTAssertEqual(opened.status, 303, sent)
            XCTAssertNotEqual(try self.cookie(set: opened), cookie, "a cookie sent twice or misshapen names no browser")
            XCTAssertNotEqual(try self.cookie(set: opened), sent)
        }
    }

    func testARequestWithTwoCookieHeadersIsRefusedBeforeAnyEndpointReadsOne() {
        let raw = "GET \(OAuthMetadata.approvalPath) HTTP/1.1\r\nHost: phone.example.com\r\n"
            + "Cookie: \(ApprovalCookie.name)=a\r\nCookie: \(ApprovalCookie.name)=b\r\n\r\n"
        guard case .rejected(let response) = HTTPRequestParser.parse(Data(raw.utf8)) else {
            return XCTFail("a request with two Cookie headers was read")
        }
        XCTAssertEqual(response.status, 400)
    }

    // MARK: - An address's own share

    func testAnAddressAtItsLimitIsRefusedAndItsWaitingRequestsStay() throws {
        let fixture = try OAuthTestServer()
        _ = try fixture.approvals.enter()
        let mine = authorize(fixture, peer: Self.ownerBrowser)
        let handle = try XCTUnwrap(OAuthTestServer.handle(in: mine))
        let cookie = try cookie(set: mine)

        // A page in the owner's browser asks again, then a peer behind the same address, twice.
        var statuses: [Int] = []
        for (state, sent) in [("a", cookie), ("b", nil), ("c", nil)] {
            statuses.append(authorize(fixture, ["state": state], cookie: sent, peer: Self.ownerBrowser).status)
        }

        XCTAssertEqual(statuses, [303, 503, 503], "one more place for this address, then none")
        XCTAssertEqual(page(fixture, handle: handle, cookie: cookie, peer: Self.ownerBrowser).status, 200,
                       "the owner's own request still waits")
        XCTAssertEqual(fixture.approvals.desk.owner.pending().count,
                       TimingConstants.oauthApprovalMaxPendingPerAddress)
    }
}
