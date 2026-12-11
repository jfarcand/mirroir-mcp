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
// ABOUTME: Tests for the approval of an authorization request: authorize opens one only while someone waits on the Mac,
// ABOUTME: its page asks for the code the Mac shows and takes it from its own browser only, and the answer is collected once.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class OAuthApprovalEndpointTests: XCTestCase {

    private var fixture: OAuthTestServer!
    private var desk: ApprovalDesk { fixture.approvals.desk }

    override func setUpWithError() throws {
        fixture = try OAuthTestServer()
    }

    override func tearDown() {
        fixture = nil
    }

    private func authorize(_ overrides: [String: String?] = [:], headers: [String: String] = [:],
                           from host: String = OAuthTestServer.peer.host) -> HTTPResponse {
        fixture.get(OAuthMetadata.authorizePath, query: OAuthTestServer.authorizeParameters(overrides),
                    headers: headers, peer: PeerAddress(host: host))
    }

    private func html(_ response: HTTPResponse) -> String {
        String(decoding: response.body, as: UTF8.self)
    }

    /// Someone waits, the browser asks: the redirect to the pending page, and its handle.
    private func asked(_ overrides: [String: String?] = [:]) throws -> (waiter: ApprovalDesk.WaiterID, handle: String) {
        let waiter = try fixture.approvals.enter()
        let response = authorize(overrides)
        XCTAssertEqual(response.status, 303)
        return (waiter, try XCTUnwrap(OAuthTestServer.handle(in: response)))
    }

    private func pendingPage(_ handle: String) -> HTTPResponse {
        fixture.get(OAuthMetadata.approvalPath, query: [OAuthApprovalEndpoint.handleParameter: handle])
    }

    private func send(_ typed: String, to handle: String, headers: [String: String] = [:]) -> HTTPResponse {
        fixture.server.respond(to: ApprovalPageText.submission(handle: handle, typed: typed, headers: headers),
                               peer: OAuthTestServer.peer)
    }

    private func triesLeft(_ handle: String) -> Int? {
        fixture.approvals.triesLeft(handle)
    }

    // MARK: - Opening

    func testWithNobodyWaitingThePageSaysToRunTheCommand() throws {
        let response = authorize()
        XCTAssertEqual(response.status, 200)
        XCTAssertTrue(html(response).contains("<h1>Approve on your Mac</h1>"))
        XCTAssertTrue(html(response).contains("run <code>mirroir-mcp auth approve</code> and then reload this page."))
        XCTAssertTrue(html(response).contains("Nothing was sent to the application."))
        XCTAssertFalse(ApprovalPageText.asksForACode(html(response)), "nothing waits for a code")
        _ = try fixture.approvals.enter()
        XCTAssertEqual(desk.owner.pending(), [], "the request asked with nobody waiting was not stored")
    }

    func testAuthorizeRedirectsToAPageThatAsksForTheCodeTheMacShows() throws {
        fixture.approvals.bytes.script(["WDJBMJKL"])
        _ = try fixture.approvals.enter()
        let response = authorize()
        XCTAssertEqual(response.status, 303)
        let location = try XCTUnwrap(response.headers["Location"])
        let handle = try XCTUnwrap(OAuthTestServer.handle(in: response))
        XCTAssertEqual(location, "/oauth/authorize/pending?request=\(handle)")
        XCTAssertEqual(response.headers["Cache-Control"], "no-store")
        XCTAssertEqual(desk.owner.pending().map(\.code), ["WDJB-MJKL"], "the Mac lists the request with its code")

        let page = pendingPage(handle)
        XCTAssertEqual(page.status, 200)
        let text = html(page)
        XCTAssertTrue(text.contains("<h1>Allow access to this Mac's iPhone?</h1>"))
        XCTAssertTrue(ApprovalPageText.asksForACode(text), text)
        XCTAssertFalse(text.contains("http-equiv"), "the page does not reload over what is being typed")
        for shown in ["Example App", "https://app.example.com/client.json", "app.example.com",
                      "https://phone.example.com/mcp", "mcp offline_access"] {
            XCTAssertTrue(text.contains("<dd>\(shown)</dd>"), shown)
        }
        for code in ["WDJBMJKL", "WDJB-MJKL", "wdjb"] {
            XCTAssertFalse(text.lowercased().contains(code.lowercased()), "the page shows the code")
            XCTAssertFalse(location.lowercased().contains(code.lowercased()), "the address holds the code")
        }
        XCTAssertFalse(text.contains("class=\"notice warning\""), "a web application's request carries no local-app warning")
        XCTAssertFalse(text.contains(handle), "the page does not repeat its handle")
    }

    func testOnlyATopLevelNavigationOpensAnApproval() throws {
        _ = try fixture.approvals.enter()
        let notNavigations: [[String: String]] = [
            ["sec-fetch-mode": "no-cors", "sec-fetch-dest": "image"],
            ["sec-fetch-mode": "cors", "sec-fetch-dest": "empty"],
            ["sec-fetch-mode": "navigate", "sec-fetch-dest": "iframe"],
            ["sec-fetch-mode": "navigate", "sec-fetch-dest": "frame"],
            ["sec-fetch-mode": "no-cors"],
            ["sec-fetch-dest": "script"],
        ]
        for headers in notNavigations {
            let response = authorize(headers: headers)
            XCTAssertEqual(response.status, 400, "\(headers)")
            XCTAssertTrue(html(response).contains("Open this address in a browser window."))
            XCTAssertNil(response.headers["Location"])
        }
        XCTAssertEqual(desk.owner.pending(), [], "a page's image, script request or frame stores nothing")
        for headers in [[:], ["sec-fetch-mode": "navigate", "sec-fetch-dest": "document"], ["sec-fetch-mode": "navigate"]] {
            XCTAssertEqual(authorize(headers: headers, from: "198.51.100.\(headers.count + 1)").status, 303, "\(headers)")
        }
        XCTAssertEqual(desk.owner.pending().count, 3)
    }

    func testAPrefetchStoresNothing() throws {
        _ = try fixture.approvals.enter()
        let navigation = ["sec-fetch-mode": "navigate", "sec-fetch-dest": "document"]
        let prefetches: [[String: String]] = [
            ["sec-purpose": "prefetch"], ["sec-purpose": "prefetch;prerender"], ["sec-purpose": "Prefetch; anonymous-client-ip"],
            ["purpose": "prefetch"],
        ]
        for (index, prefetch) in prefetches.enumerated() {
            let response = authorize(headers: navigation.merging(prefetch) { _, given in given },
                                     from: "198.51.100.\(index + 1)")
            XCTAssertEqual(response.status, 400, "\(prefetch)")
            XCTAssertNil(response.headers["Set-Cookie"])
        }
        XCTAssertEqual(desk.owner.pending(), [], "a prefetch takes none of an address's places")
        XCTAssertEqual(authorize(headers: navigation).status, 303, "the navigation that follows opens the request")
    }

    func testARequestThatFailsACheckOpensNothingEvenWhileSomeoneWaits() throws {
        _ = try fixture.approvals.enter()
        XCTAssertEqual(authorize(["redirect_uri": "https://evil.example/cb"]).status, 400)
        XCTAssertEqual(authorize(["client_id": "nobody"]).status, 400)
        let redirected = authorize(["response_type": "token"])
        XCTAssertEqual(redirected.status, 302)
        XCTAssertEqual(try OAuthTestServer.redirectParameters(redirected)["error"], "unsupported_response_type")
        XCTAssertEqual(desk.owner.pending(), [])
    }

    func testAFullDeskAnswers503AndStoresNothing() throws {
        _ = try fixture.approvals.enter()
        for index in 1...TimingConstants.oauthApprovalMaxPending {
            XCTAssertEqual(authorize(from: "198.51.100.\(index)").status, 303)
        }
        let response = authorize(from: "198.51.100.99")
        XCTAssertEqual(response.status, 503)
        XCTAssertEqual(response.headers["Retry-After"], "60")
        XCTAssertTrue(html(response).contains(
            "Too many requests are waiting for approval on this Mac. Each one clears when it is answered "
                + "on the Mac, or after 5 minutes. Then start again from the application."))
        XCTAssertEqual(desk.owner.pending().count, TimingConstants.oauthApprovalMaxPending)
    }

    // MARK: - The pending page

    func testReloadingThePendingPageOpensNoSecondApproval() throws {
        let (_, handle) = try asked()
        let first = html(pendingPage(handle))
        for _ in 0..<10 { XCTAssertEqual(html(pendingPage(handle)), first) }
        XCTAssertEqual(desk.owner.pending().count, 1)
    }

    func testNoPageHasAScriptAndOnlyAWaitingRequestsPageHasAForm() throws {
        let nobody = authorize()
        let (waiter, handle) = try asked()
        let pending = pendingPage(handle)
        let unknown = pendingPage("unknown")
        _ = desk.owner.refuseAll(as: waiter)
        let pages = [nobody, pending, unknown, authorize(["client_id": "nobody"]),
                     fixture.approve(["redirect_uri": "https://evil.example/cb"]), OAuthPages.continuing()]
        XCTAssertEqual(pages.map(\.status), [200, 200, 404, 400, 400, 200])
        for page in pages {
            let text = html(page).lowercased()
            for forbidden in ["<script", "<select", "<textarea", "<iframe", "javascript:", "onclick", "onload",
                              "action="] {
                XCTAssertFalse(text.contains(forbidden), "\(forbidden) in a page answered \(page.status)")
            }
            // The only links are the footer's two, to a fixed address: nothing of a request is ever a link.
            let links = text.components(separatedBy: "<a ").dropFirst()
            XCTAssertEqual(links.count, 2, "links in a page answered \(page.status)")
            for link in links {
                XCTAssertTrue(link.hasPrefix("href=\"\(OAuthPages.asyncIO)\">"), link)
            }
            XCTAssertTrue(page.headers["Content-Security-Policy"]?.hasPrefix("default-src 'none'") ?? false)
            let hasForm = page == pending
            XCTAssertEqual(text.components(separatedBy: "<form").count - 1, hasForm ? 1 : 0)
            XCTAssertEqual(text.components(separatedBy: "<input").count - 1, hasForm ? 1 : 0)
            XCTAssertTrue(page.headers["Content-Security-Policy"]?.contains(
                hasForm ? "form-action 'self'" : "form-action 'none'") ?? false)
        }
    }

    func testThePendingPageKeepsTheLoopbackWarning() throws {
        try fixture.context.clients.add(OAuthTestServer.publicClient(id: "local-tool",
                                                                    redirects: ["http://127.0.0.1/callback"]))
        let (_, handle) = try asked(["client_id": "local-tool", "redirect_uri": "http://127.0.0.1:8123/callback"])
        let text = html(pendingPage(handle))
        XCTAssertTrue(text.contains("<p class=\"notice warning\">This application receives the authorization on the computer "
            + "it runs on. Approve only if you started it yourself.</p>"), text)
        XCTAssertEqual(desk.owner.pending().map(\.loopbackOnly), [true])
    }

    func testAClientsNameIsEscapedInThePage() throws {
        try fixture.context.clients.add(OAuthClient(
            clientID: "x", name: "<script>alert(1)</script>\"", registration: .dynamic, authMethod: .none,
            secretHash: nil, grantTypes: [.authorizationCode], redirectURIs: [OAuthTestServer.redirectURI],
            createdAt: fixture.clock.now))
        let (_, handle) = try asked(["client_id": "x"])
        let text = html(pendingPage(handle))
        XCTAssertFalse(text.contains("<script>alert"))
        XCTAssertTrue(text.contains("&lt;script&gt;alert(1)&lt;/script&gt;&quot;"))
    }

    func testOtherMethodsAreNotAllowed() throws {
        let (_, handle) = try asked()
        let code = try fixture.approvals.newestCode()
        var fields = OAuthTestServer.authorizeParameters()
        fields["code"] = code
        fields[OAuthApprovalEndpoint.handleParameter] = handle
        let methods: [(path: String, methods: [String], allow: String)] = [
            (OAuthMetadata.authorizePath, ["POST", "PUT", "DELETE", "PATCH"], "GET"),
            (OAuthMetadata.approvalPath, ["PUT", "DELETE", "PATCH", "OPTIONS"], "GET, POST"),
        ]
        for (path, verbs, allow) in methods {
            for method in verbs {
                var headers = OAuthTestServer.browserCookie
                headers["content-type"] = OAuthHTTP.formMediaType
                headers["origin"] = OAuthTestServer.issuer
                let response = fixture.server.respond(
                    to: HTTPRequest(method: method, path: path, query: OAuthTestServer.form(fields), headers: headers,
                                    body: Data(OAuthTestServer.form(fields).utf8)),
                    peer: OAuthTestServer.peer)
                XCTAssertEqual(response.status, 405, "\(method) \(path)")
                XCTAssertEqual(response.headers["Allow"], allow)
            }
        }
        XCTAssertEqual(triesLeft(handle), TimingConstants.oauthApprovalMaxWrongCodes, "the request still waits, uncounted")
    }

    func testThePendingPageHasItsOwnRateLimit() throws {
        fixture = try OAuthTestServer(limiter: OAuthRateLimiter(limits: [.approval: 2]))
        let (_, handle) = try asked()
        XCTAssertEqual(pendingPage(handle).status, 200)
        XCTAssertEqual(send("ZZZZZZZZ", to: handle).status, 400, "a code sent counts against the page's limit")
        XCTAssertEqual(send(try fixture.approvals.newestCode(), to: handle).status, 429)
        XCTAssertEqual(pendingPage(handle).status, 429)
        XCTAssertEqual(authorize(from: "198.51.100.2").status, 303, "the authorize endpoint is counted apart")
    }

    // MARK: - The code

    func testTheMacsCodeSentFromThePageApprovesAndThePageRedirectsWithACodeOnce() throws {
        let (_, handle) = try asked()
        XCTAssertEqual(pendingPage(handle).status, 200, "nothing is issued before the code arrives")
        let sent = send(try fixture.approvals.newestCode(), to: handle)
        XCTAssertEqual(sent.status, 200)
        XCTAssertTrue(ApprovalPageText.continues(html(sent)), html(sent))
        XCTAssertNil(sent.headers["Location"], "a redirect after a form would meet the form's form-action 'self'")
        XCTAssertEqual(desk.owner.pending(), [])
        XCTAssertEqual(desk.owner.enter() == .busy, false, "the approval ended the owner's wait")

        let collected = pendingPage(handle)
        XCTAssertEqual(collected.status, 303)
        let parameters = try OAuthTestServer.redirectParameters(collected)
        XCTAssertTrue(collected.headers["Location"]?.hasPrefix(OAuthTestServer.redirectURI + "?") ?? false)
        XCTAssertEqual(parameters["state"], "st4te")
        XCTAssertEqual(parameters["iss"], OAuthTestServer.issuer)
        XCTAssertEqual(fixture.exchange(try XCTUnwrap(parameters["code"])).status, 200)
        let again = pendingPage(handle)
        XCTAssertEqual(again.status, 404, "an answer is collected once")
        XCTAssertNil(again.headers["Location"])
    }

    func testTheCodeIsReadAsAPersonTypesIt() throws {
        fixture.approvals.bytes.script(["WDJBMJKL"])
        let (_, handle) = try asked()
        XCTAssertTrue(ApprovalPageText.continues(html(send(" wdjb mjkl ", to: handle))))
        XCTAssertEqual(pendingPage(handle).status, 303)
    }

    func testAWrongCodeShowsThePageAgainWithTheTriesLeftAndNotWhatWasTyped() throws {
        let (_, handle) = try asked()
        let wrong = send("QQQQ-XXXX", to: handle)
        XCTAssertEqual(wrong.status, 400)
        XCTAssertTrue(ApprovalPageText.asksForACode(html(wrong)))
        XCTAssertTrue(html(wrong).contains("That is not this request's code. 4 tries left before the request is refused."))
        XCTAssertFalse(html(wrong).contains("QQQQ"), "what was typed is not shown back")
        XCTAssertEqual(wrong.headers, OAuthPages.formHeaders)
        XCTAssertEqual(triesLeft(handle), TimingConstants.oauthApprovalMaxWrongCodes - 1)
        XCTAssertEqual(desk.owner.pending().count, 1)
    }

    func testACodeFromAnotherOriginIsRefusedAndNotCounted() throws {
        let (_, handle) = try asked()
        let code = try fixture.approvals.newestCode()
        for origin in ["https://evil.example", "null", "https://phone.example.com.evil.example", "http://phone.example.com"] {
            let refused = send(code, to: handle, headers: ["origin": origin])
            XCTAssertEqual(refused.status, 403, origin)
            XCTAssertNil(refused.headers["Location"])
        }
        XCTAssertEqual(triesLeft(handle), TimingConstants.oauthApprovalMaxWrongCodes)
        let noOrigin = ApprovalPageText.submission(handle: handle, typed: code, origin: nil)
        XCTAssertEqual(fixture.server.respond(to: noOrigin, peer: OAuthTestServer.peer).status, 200,
                       "a browser that sends no Origin is judged by its cookie and its code")
    }

    func testACodeWithoutTheBrowsersCookieIsNotFoundAndNotCounted() throws {
        let (_, handle) = try asked()
        let code = try fixture.approvals.newestCode()
        let other = "\(ApprovalCookie.name)=\(String(repeating: "o", count: ApprovalCookie.valueLength))"
        for cookie in ["", other, "code=\(code)"] {
            let refused = send(code, to: handle, headers: ["cookie": cookie])
            XCTAssertEqual(refused.status, 404, cookie)
            XCTAssertFalse(ApprovalPageText.continues(html(refused)))
        }
        XCTAssertEqual(triesLeft(handle), TimingConstants.oauthApprovalMaxWrongCodes)
        XCTAssertEqual(desk.owner.pending().count, 1)
    }

    func testABodyThatIsNotAFormIsRefusedAndNotCounted() throws {
        let (_, handle) = try asked()
        let code = try fixture.approvals.newestCode()
        var headers = OAuthTestServer.browserCookie
        headers["content-type"] = "application/json"
        headers["origin"] = OAuthTestServer.issuer
        let json = HTTPRequest(method: "POST", path: OAuthMetadata.approvalPath,
                               query: OAuthTestServer.form([OAuthApprovalEndpoint.handleParameter: handle]),
                               headers: headers, body: try JSONSerialization.data(withJSONObject: ["code": code]))
        XCTAssertEqual(fixture.server.respond(to: json, peer: OAuthTestServer.peer).status, 400)
        XCTAssertEqual(triesLeft(handle), TimingConstants.oauthApprovalMaxWrongCodes)
    }

    func testARefusalGoesBackToAVerifiedClientAsAccessDenied() throws {
        let (waiter, handle) = try asked()
        XCTAssertEqual(desk.owner.refuseAll(as: waiter), .refused(count: 1))
        let collected = pendingPage(handle)
        XCTAssertEqual(collected.status, 303)
        let parameters = try OAuthTestServer.redirectParameters(collected)
        XCTAssertEqual(parameters["error"], "access_denied")
        XCTAssertEqual(parameters["state"], "st4te")
        XCTAssertEqual(parameters["iss"], OAuthTestServer.issuer)
        XCTAssertNil(parameters["code"])
        XCTAssertEqual(pendingPage(handle).status, 404)
    }

    func testAnUnknownHandleAndNoHandleGetTheSameAnswer() throws {
        _ = try asked()
        let unknown = pendingPage("no-such-request")
        XCTAssertEqual(unknown.status, 404)
        XCTAssertTrue(html(unknown).contains("This request has expired, was already answered, or was opened in "
            + "another browser. Go back to the application and start again."))
        XCTAssertFalse(html(unknown).contains("http-equiv"))
        XCTAssertEqual(fixture.get(OAuthMetadata.approvalPath), unknown, "and so does a request with no handle")
        XCTAssertEqual(send("ZZZZZZZZ", to: "no-such-request"), unknown)
    }

    func testAClientRemovedBeforeItsAnswerIsCollectedGetsNoCode() throws {
        let (_, handle) = try asked()
        _ = send(try fixture.approvals.newestCode(), to: handle)
        XCTAssertTrue(try fixture.context.clients.remove(id: OAuthTestServer.publicClientID))
        let collected = pendingPage(handle)
        XCTAssertEqual(collected.status, 400)
        XCTAssertNil(collected.headers["Location"])
    }
}
