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
// ABOUTME: A browser that asks for authorization is answered the same whether or not the owner waits on the Mac,
// ABOUTME: and a sign-in page opened before the owner starts waiting is still approved from that same page.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class OAuthAuthorizeUniformTests: XCTestCase {

    /// What an observer sees of one answer: its status, its header names and
    /// its body, the cookie's random value and the request's handle left out.
    private struct Seen: Equatable {
        let status: Int
        let headers: [String]
        let body: String
        let location: String?

        init(_ response: HTTPResponse) {
            status = response.status
            headers = response.headers.keys.sorted()
            body = String(decoding: response.body, as: UTF8.self)
            location = response.headers["Location"].map { $0.components(separatedBy: "?").first ?? $0 }
        }
    }

    /// Authorize from a browser holding no cookie, follow to its page with the
    /// cookie it was given, send a wrong code, then ask again from the same address.
    private func observe(_ fixture: OAuthTestServer) -> [Seen] {
        let query = OAuthTestServer.authorizeParameters()
        let asked = fixture.server.respond(
            to: HTTPRequest(method: "GET", path: OAuthMetadata.authorizePath, query: OAuthTestServer.form(query),
                            headers: [:], body: Data()),
            peer: OAuthTestServer.peer)
        var seen = [Seen(asked)]
        guard let handle = OAuthTestServer.handle(in: asked), let cookie = asked.headers["Set-Cookie"],
              let value = cookie.split(separator: ";").first else { return seen }
        let browser = ["cookie": String(value)]
        seen.append(Seen(fixture.get(OAuthMetadata.approvalPath,
                                     query: [OAuthApprovalEndpoint.handleParameter: handle], headers: browser)))
        seen.append(Seen(fixture.server.respond(
            to: ApprovalPageText.submission(handle: handle, typed: "AAAA-AAAA", headers: browser),
            peer: OAuthTestServer.peer)))
        seen.append(Seen(fixture.get(OAuthMetadata.authorizePath, query: query, headers: browser)))
        return seen
    }

    func testTheAnswersAreTheSameWhetherOrNotTheOwnerWaits() throws {
        let idle = try OAuthTestServer()
        let waiting = try OAuthTestServer()
        _ = try waiting.approvals.enter()
        let seen = observe(idle)
        XCTAssertEqual(seen.count, 4, "the request was stored and has a page")
        XCTAssertEqual(seen, observe(waiting))
    }

    func testAPageOpenedBeforeTheWaitIsApprovedWithoutStartingAgain() throws {
        let fixture = try OAuthTestServer()
        let asked = fixture.get(OAuthMetadata.authorizePath, query: OAuthTestServer.authorizeParameters())
        let handle = try XCTUnwrap(OAuthTestServer.handle(in: asked))
        let page = fixture.follow(asked)
        XCTAssertTrue(ApprovalPageText.asksForACode(String(decoding: page.body, as: UTF8.self)))
        _ = try fixture.approvals.enter()
        let code = try fixture.approvals.newestCode()
        let sent = fixture.server.respond(to: ApprovalPageText.submission(handle: handle, typed: code),
                                          peer: OAuthTestServer.peer)
        XCTAssertTrue(ApprovalPageText.continues(String(decoding: sent.body, as: UTF8.self)))
        let back = fixture.follow(asked)
        XCTAssertEqual(back.status, 303)
        let issued = try XCTUnwrap(OAuthTestServer.redirectParameters(back)["code"])
        let tokens = fixture.exchange(issued)
        XCTAssertEqual(tokens.status, 200)
        XCTAssertNotNil(try OAuthTestServer.json(tokens)["access_token"] as? String)
    }
}
