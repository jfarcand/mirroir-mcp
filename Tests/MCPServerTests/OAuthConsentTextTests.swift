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
// ABOUTME: What a client supplied is shown on the authorize pages as the terminal shows it: no character that hides or reorders text.
// ABOUTME: And a redirect URI or a client id whose host is not ASCII is refused, so no look-alike host is ever shown.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class OAuthConsentTextTests: XCTestCase {

    private func html(_ response: HTTPResponse) -> String { String(decoding: response.body, as: UTF8.self) }

    private func register(_ fixture: OAuthTestServer, name: String, redirect: String) throws -> HTTPResponse {
        let body = try JSONSerialization.data(withJSONObject: [
            "client_name": name, "redirect_uris": [redirect], "token_endpoint_auth_method": "none",
        ] as [String: Any])
        return fixture.server.respond(
            to: HTTPRequest(method: "POST", path: OAuthMetadata.registerPath,
                            headers: ["content-type": "application/json"], body: body), peer: OAuthTestServer.peer)
    }

    func testThePagesShowNoCharacterThatHidesOrReordersText() throws {
        let names = ["Claude\u{202E}ia.edualc//:sptth", "Cl\u{200B}aude\u{2066}", "Claude\u{1B}[2J", "Cla\u{0007}ude"]
        for name in names {
            let request = try ApprovalDeskHarness.request(clientID: "id\u{202E}x", name: name)
            let consent = OAuthPages.Consent(request)
            for page in [OAuthPages.pending(consent, triesLeft: 5), OAuthPages.pending(consent, triesLeft: 1, wrongCode: true)] {
                let dropped = html(page).unicodeScalars.filter {
                    [.format, .control, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator]
                        .contains($0.properties.generalCategory)
                }
                XCTAssertTrue(dropped.isEmpty, "\(name.debugDescription) leaves \(dropped.map { $0.value })")
            }
        }
    }

    func testThePagesCutWhatAClientSuppliedAsTheTerminalDoes() throws {
        let long = String(repeating: "N", count: TimingConstants.oauthApprovalMaxFieldCharacters + 40)
        let page = html(OAuthPages.pending(OAuthPages.Consent(try ApprovalDeskHarness.request(name: long)),
                                           triesLeft: 5))
        XCTAssertTrue(page.contains(String(repeating: "N", count: TimingConstants.oauthApprovalMaxFieldCharacters)))
        XCTAssertFalse(page.contains(String(repeating: "N", count: TimingConstants.oauthApprovalMaxFieldCharacters + 1)))
    }

    func testARedirectWhoseHostIsNotASCIIIsNeverAccepted() throws {
        let lookalikes = ["https://cl\u{0430}ude.ai/cb", "https://claude.ai/c\u{0430}llback", "https://claude.ai\u{3002}evil.example/cb",
                          "https://cl\u{0430}ude.ai:8443/cb"]
        for redirect in lookalikes {
            XCTAssertFalse(RedirectURIRules.isAcceptable(redirect), redirect)
            let fixture = try OAuthTestServer()
            XCTAssertEqual(try register(fixture, name: "Claude", redirect: redirect).status, 400, redirect)
        }
        XCTAssertTrue(RedirectURIRules.isAcceptable("https://xn--bcher-kva.example/cb"),
                      "the xn-- form is ASCII and is shown as it is")
        XCTAssertTrue(RedirectURIRules.isAcceptable("https://claude.ai/api/mcp/auth_callback"))
    }

    func testAClientIDWhoseHostIsNotASCIIOpensNothing() throws {
        let fixture = try OAuthTestServer()
        _ = try fixture.approvals.enter()
        for clientID in ["https://cl\u{0430}ude.ai/client.json", "https://claude.ai/cli\u{0435}nt.json"] {
            if case .success = CIMDDocument.checkURL(clientID) { XCTFail("accepted \(clientID)") }
            let asked = fixture.get(OAuthMetadata.authorizePath, query: OAuthTestServer.authorizeParameters(
                ["client_id": clientID, "redirect_uri": "https://claude.ai/cb"]))
            XCTAssertEqual(asked.status, 400, clientID)
        }
        XCTAssertTrue(fixture.approvals.desk.owner.pending().isEmpty)
    }

    // MARK: - A host is shown whole or not at all

    /// A valid DNS name longer than what a row shows, whose first labels read as another site.
    private static let longHost = "claude.ai." + String(repeating: "a", count: 63) + "."
        + String(repeating: "b", count: 63) + ".evil.example"

    func testAHostTooLongToBeShownWholeIsRefusedEverywhere() throws {
        XCTAssertGreaterThan(Self.longHost.count, TimingConstants.oauthApprovalMaxFieldCharacters)
        let redirect = "https://\(Self.longHost)/cb"
        XCTAssertFalse(RedirectURIRules.isAcceptable(redirect))
        if case .success = CIMDDocument.checkURL("https://\(Self.longHost)/client.json") {
            XCTFail("a client id whose host cannot be shown whole was accepted")
        }
        let fixture = try OAuthTestServer()
        XCTAssertEqual(try register(fixture, name: "Claude", redirect: redirect).status, 400)

        // A client stored before the rule, or by hand: its redirect matches by its text, and still opens nothing.
        _ = try fixture.approvals.enter()
        for stored in [redirect, "https://cl\u{0430}ude.ai/cb"] {
            let clientID = "stored-\(stored.count)"
            try fixture.context.clients.add(OAuthTestServer.publicClient(id: clientID, redirects: [stored]))
            let asked = fixture.get(OAuthMetadata.authorizePath, query: OAuthTestServer.authorizeParameters(
                ["client_id": clientID, "redirect_uri": stored]))
            XCTAssertEqual(asked.status, 400, stored)
            XCTAssertNil(asked.headers["Location"])
            XCTAssertTrue(fixture.approvals.desk.owner.pending().isEmpty, stored)
        }
    }

    func testTheLongestHostAcceptedIsShownWholeOnThePageAndInTheTerminal() throws {
        let label = String(repeating: "h", count: 63)
        let host = "\(label).\(label)".prefix(TimingConstants.oauthApprovalMaxFieldCharacters - ".example".count) + ".example"
        XCTAssertEqual(host.count, TimingConstants.oauthApprovalMaxFieldCharacters)
        let redirect = "https://\(host)/cb"
        XCTAssertTrue(RedirectURIRules.isAcceptable(redirect))
        let request = try ApprovalDeskHarness.request(redirect: redirect)
        XCTAssertTrue(html(OAuthPages.pending(OAuthPages.Consent(request), triesLeft: 5)).contains(">\(host)<"))
        let listing = ApprovalPrompt.listing([ApprovalSummary(request, address: "203.0.113.7", ageSeconds: 1,
                                                              code: "WDJBMJKL")])
        XCTAssertTrue(listing.contains(host + "\n"), listing)
    }

    func testThePageShowsTheReturnAddressFirstAndASelfChosenNameAsUnverified() throws {
        let request = try ApprovalDeskHarness.request(name: "Claude", redirect: "https://evil.example/cb")
        let page = html(OAuthPages.pending(OAuthPages.Consent(request), triesLeft: 5))
        let returns = try XCTUnwrap(page.range(of: "<dt>Returns to</dt><dd><strong>evil.example</strong></dd>"))
        let name = try XCTUnwrap(page.range(of: "<dd>claims to be &quot;Claude&quot; (not verified)</dd>"), page)
        XCTAssertLessThan(returns.lowerBound, name.lowerBound, "the return address comes first")
        XCTAssertEqual(page.components(separatedBy: "<dt>").count, 6, "five rows")
    }

    func testANameTheOwnerGaveIsShownAsItIs() throws {
        let made = OAuthClient.machine(named: "ci", now: Date(timeIntervalSince1970: 1_900_000_000)).client
        let owned = OAuthClient(clientID: made.clientID, name: "Desk app", registration: .owner, authMethod: .none,
                                secretHash: nil, grantTypes: [.authorizationCode], redirectURIs: ["https://desk.example/cb"],
                                createdAt: made.createdAt)
        let base = try ApprovalDeskHarness.request()
        let request = OAuthAuthorizeEndpoint.Approved(
            client: owned, verified: true, redirectURI: "https://desk.example/cb", state: nil, scope: base.scope,
            resource: base.resource, codeChallenge: base.codeChallenge)
        let page = html(OAuthPages.pending(OAuthPages.Consent(request), triesLeft: 5))
        XCTAssertTrue(page.contains("<dt>Application</dt><dd>Desk app</dd>"), page)
        let listing = ApprovalPrompt.listing([ApprovalSummary(request, address: "203.0.113.7", ageSeconds: 1,
                                                              code: "WDJBMJKL")])
        XCTAssertTrue(listing.contains("    name         Desk app\n"), listing)
    }
}
