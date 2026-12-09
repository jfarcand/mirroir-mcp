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
// ABOUTME: A waiting request that is dropped answers its browser's next load as refused: access_denied for a verified client,
// ABOUTME: a page for a metadata-document client not fetched yet. Each way a request is dropped is tried, for both.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class OAuthApprovalDroppedTests: XCTestCase {

    private static let documentClient = "https://claude.ai/oauth/mcp-oauth-client-metadata"
    private static let documentCallback = "https://claude.ai/api/mcp/auth_callback"

    /// How a waiting request is dropped. Each runs after the request was opened, with its wait.
    private enum Drop: CaseIterable {
        case anotherApproved, refusedOnTheMac, waitLeft, waitTimedOut, requestTimedOut, tooManyWrongCodes,
             waitOutOfWrongCodes
    }

    private var fixture: OAuthTestServer!

    override func setUpWithError() throws {
        fixture = try OAuthTestServer()
    }

    override func tearDown() {
        fixture = nil
    }

    private func html(_ response: HTTPResponse) -> String { String(decoding: response.body, as: UTF8.self) }

    private func page(_ handle: String, cookie: String? = nil) -> HTTPResponse {
        let headers = cookie.map { ["cookie": $0] } ?? [:]
        return fixture.get(OAuthMetadata.approvalPath, query: [OAuthApprovalEndpoint.handleParameter: handle],
                           headers: headers)
    }

    private func send(_ typed: String, to handle: String) -> HTTPResponse {
        fixture.server.respond(to: ApprovalPageText.submission(handle: handle, typed: typed),
                               peer: OAuthTestServer.peer)
    }

    /// Open a request of the registered client, or of a metadata-document client not fetched yet,
    /// then drop it `how`. Returns its handle and its code.
    private func openAndDrop(_ how: Drop, documentClient: Bool) throws -> (handle: String, code: String) {
        let waiter = try fixture.approvals.enter()
        let lateInTheWait = TimeInterval(TimingConstants.oauthApprovalLifetimeSeconds / 2)
        if how == .waitTimedOut {
            // Opened near the end of the wait, so the wait ends before the request's own time does.
            fixture.approvals.clock.advance(TimeInterval(TimingConstants.oauthApprovalWaitSeconds) - lateInTheWait)
        }
        let overrides: [String: String?] = documentClient
            ? ["client_id": Self.documentClient, "redirect_uri": Self.documentCallback] : [:]
        let asked = fixture.get(OAuthMetadata.authorizePath, query: OAuthTestServer.authorizeParameters(overrides))
        let handle = try XCTUnwrap(OAuthTestServer.handle(in: asked), "\(how)")
        let code = try fixture.approvals.newestCode()
        switch how {
        case .anotherApproved:
            let other = fixture.get(OAuthMetadata.authorizePath, query: OAuthTestServer.authorizeParameters(),
                                    peer: PeerAddress(host: "198.51.100.40"))
            let otherHandle = try XCTUnwrap(OAuthTestServer.handle(in: other))
            XCTAssertTrue(ApprovalPageText.continues(html(send(try fixture.approvals.newestCode(), to: otherHandle))))
        case .refusedOnTheMac:
            XCTAssertEqual(fixture.approvals.desk.owner.refuseAll(as: waiter), .refused(count: 1))
        case .waitLeft:
            fixture.approvals.desk.owner.leave(waiter)
        case .waitTimedOut:
            fixture.approvals.clock.advance(lateInTheWait)
        case .requestTimedOut:
            fixture.approvals.clock.advance(TimeInterval(TimingConstants.oauthApprovalLifetimeSeconds))
        case .tooManyWrongCodes:
            for _ in 1..<TimingConstants.oauthApprovalMaxWrongCodes {
                XCTAssertEqual(send("QQQQQQQQ", to: handle).status, 400)
            }
            XCTAssertTrue(ApprovalPageText.continues(html(send("QQQQQQQQ", to: handle))),
                          "the last wrong code refuses the request, and its page goes on to say so")
        case .waitOutOfWrongCodes:
            // Other requests from other addresses spend all but one of the wait's wrong codes.
            var left = TimingConstants.oauthApprovalMaxWrongCodesPerWait - 1
            var host = 0
            while left > 0 {
                host += 1
                let other = try fixture.approvals.open(from: "198.51.100.\(host)")
                let tries = min(TimingConstants.oauthApprovalMaxWrongCodes, left)
                for _ in 0..<tries { _ = fixture.approvals.desk.browser.submit(handle: other, typed: "QQQQQQQQ") }
                left -= tries
            }
            XCTAssertTrue(ApprovalPageText.continues(html(send("QQQQQQQQ", to: handle))),
                          "the wrong code that ends the wait refuses this request too, and its page goes on")
        }
        return (handle, code)
    }

    private func leaveAnyWait() {
        if case .waiting(let waiter) = fixture.approvals.desk.owner.enter() { fixture.approvals.desk.owner.leave(waiter) }
    }

    func testADroppedRequestOfAVerifiedClientGoesBackAsAccessDenied() throws {
        for how in Drop.allCases {
            fixture = try OAuthTestServer()
            let (handle, _) = try openAndDrop(how, documentClient: false)
            let answered = page(handle)
            XCTAssertEqual(answered.status, 303, "\(how)")
            XCTAssertTrue(answered.headers["Location"]?.hasPrefix(OAuthTestServer.redirectURI + "?") ?? false, "\(how)")
            let parameters = try OAuthTestServer.redirectParameters(answered)
            XCTAssertEqual(parameters["error"], "access_denied", "\(how)")
            XCTAssertEqual(parameters["state"], "st4te", "\(how)")
            XCTAssertEqual(parameters["iss"], OAuthTestServer.issuer, "\(how)")
            XCTAssertNil(parameters["code"], "\(how)")
            XCTAssertEqual(page(handle).status, 404, "\(how): the answer is handed out once")
        }
    }

    func testADroppedRequestOfAMetadataDocumentClientNotFetchedYetGetsAPage() throws {
        for how in Drop.allCases {
            fixture = try OAuthTestServer()
            let (handle, _) = try openAndDrop(how, documentClient: true)
            let answered = page(handle)
            XCTAssertEqual(answered.status, 200, "\(how)")
            XCTAssertNil(answered.headers["Location"], "\(how): nothing goes to a redirect URI not confirmed")
            XCTAssertTrue(html(answered).contains("<h1>Denied</h1><p>The application was not given access. "
                + "Go back to the application and start again.</p>"), "\(how)")
            let fetched = fixture.metadata.fetched.filter { $0.absoluteString == Self.documentClient }
            XCTAssertEqual(fetched, [], "\(how): the document of a request that was not approved is never fetched")
        }
    }

    func testTheRightCodeOfADroppedRequestApprovesNothing() throws {
        for how in Drop.allCases {
            fixture = try OAuthTestServer()
            let (handle, code) = try openAndDrop(how, documentClient: false)
            leaveAnyWait()
            let sent = send(code, to: handle)
            XCTAssertEqual(sent.status, 200, "\(how)")
            XCTAssertTrue(ApprovalPageText.continues(html(sent)), "\(how)")
            let parameters = try OAuthTestServer.redirectParameters(page(handle))
            XCTAssertEqual(parameters["error"], "access_denied", "\(how)")
            XCTAssertNil(parameters["code"], "\(how)")
        }
    }

    func testAnotherBrowserIsToldADroppedRequestDoesNotExist() throws {
        let (handle, _) = try openAndDrop(.waitLeft, documentClient: false)
        let other = "\(ApprovalCookie.name)=\(String(repeating: "o", count: ApprovalCookie.valueLength))"
        let stranger = page(handle, cookie: other)
        XCTAssertEqual(stranger.status, 404)
        XCTAssertNil(stranger.headers["Location"])
        XCTAssertEqual(try OAuthTestServer.redirectParameters(page(handle))["error"], "access_denied",
                       "the stranger's question left the answer for its own browser")
    }

    func testADroppedRequestIsForgottenAfterItsTime() throws {
        let (handle, _) = try openAndDrop(.refusedOnTheMac, documentClient: false)
        fixture.approvals.clock.advance(TimeInterval(TimingConstants.oauthApprovalCollectDroppedSeconds))
        XCTAssertEqual(page(handle).status, 404)
        XCTAssertLessThanOrEqual(TimingConstants.oauthApprovalLifetimeSeconds + TimingConstants.oauthApprovalCollectDroppedSeconds,
                                 ApprovalCookie.lifetime, "the browser keeps its cookie as long as its answer is kept")
    }
}
