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
// ABOUTME: Client ID Metadata Documents: URL rules, document checks, and the authorize flow that fetches a document
// ABOUTME: only after the owner approved, never redirects for an unconfirmed client, and refreshes or keeps stored rows.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class CIMDTests: XCTestCase {

    private static let url = "https://claude.ai/oauth/claude-code-client-metadata"
    private static let callback = "https://claude.ai/api/mcp/auth_callback"

    private var fixture: OAuthTestServer!

    override func setUpWithError() throws {
        fixture = try OAuthTestServer()
    }

    override func tearDown() {
        fixture = nil
    }

    private static func document(_ extra: [String: Any] = [:]) -> [String: Any] {
        var body: [String: Any] = ["client_id": url, "client_name": "Claude", "redirect_uris": [callback]]
        body.merge(extra) { _, given in given }
        return body
    }

    private static func client(_ body: [String: Any], maxAge: TimeInterval? = nil) throws -> Result<OAuthClient, CIMDDocument.Refusal> {
        CIMDDocument.client(from: try JSONSerialization.data(withJSONObject: body), url: url,
                            now: Date(timeIntervalSince1970: 1_000), maxAge: maxAge, inactivity: 100)
    }

    /// The overrides of an authorization request from the metadata-document client.
    private static let request: [String: String?] = ["client_id": url, "redirect_uri": callback]

    // MARK: - URL rules

    func testAUsableDocumentURL() {
        XCTAssertNotNil(try? CIMDDocument.checkURL(Self.url).get())
        XCTAssertNotNil(try? CIMDDocument.checkURL("https://app.example.com/client.json?v=2").get())
        XCTAssertTrue(CIMDDocument.isMetadataDocumentID(Self.url))
        XCTAssertFalse(CIMDDocument.isMetadataDocumentID("mirroir-dcr-1"))
    }

    func testURLsThatAreNeverFetched() {
        for url in [
            "http://app.example.com/client.json", "https://app.example.com", "https://app.example.com/",
            "https://app.example.com:8443/client.json", "https://user:pw@app.example.com/client.json",
            "https://app.example.com/client.json#frag", "https://app.example.com/a/../client.json",
            "https://app.example.com/./client.json", "https://App.Example.com/client.json",
            "https://app.example.com/client json", "https://app.example.com/client\u{7}.json",
            "https://app.example.com/" + String(repeating: "a", count: TimingConstants.oauthMaxClientIDURLLength),
        ] {
            XCTAssertNil(try? CIMDDocument.checkURL(url).get(), url)
        }
    }

    // MARK: - Document checks

    func testAValidDocumentBecomesAnAuthorizedPublicClient() throws {
        let client = try Self.client(Self.document(["grant_types": ["authorization_code", "urn:jwt-bearer"],
                                                    "client_uri": "https://claude.ai"]), maxAge: 60).get()
        XCTAssertEqual(client.clientID, Self.url)
        XCTAssertEqual(client.name, "Claude")
        XCTAssertEqual(client.registration, .metadataDocument)
        XCTAssertFalse(client.isConfidential)
        XCTAssertEqual(client.grantTypes, [.authorizationCode, .refreshToken], "unknown grants are dropped")
        XCTAssertEqual(client.redirectURIs, [Self.callback])
        XCTAssertEqual(client.clientURI, "https://claude.ai")
        XCTAssertEqual(client.authorizedAt, Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(client.expiresAt, Date(timeIntervalSince1970: 1_100))
        XCTAssertEqual(client.refreshAt, Date(timeIntervalSince1970: 1_060), "a shorter max-age wins over a day")
        XCTAssertEqual(try Self.client(Self.document()).get().refreshAt,
                       Date(timeIntervalSince1970: 1_000 + TimeInterval(TimingConstants.oauthMetadataDocumentLifetimeSeconds)))
    }

    func testDocumentsThatAreRefused() throws {
        let refused: [[String: Any]] = [
            Self.document(["client_id": "https://evil.example/client.json"]),
            Self.document(["token_endpoint_auth_method": "client_secret_basic"]),
            Self.document(["redirect_uris": []]),
            Self.document(["redirect_uris": ["http://claude.ai/callback"]]),
            Self.document(["redirect_uris": ["https://*.claude.ai/callback"]]),
            Self.document(["grant_types": ["refresh_token"]]),
            Self.document(["response_types": ["token"]]),
            Self.document(["client_name": "line\nbreak"]),
        ]
        for body in refused {
            XCTAssertNil(try? Self.client(body).get(), "\(body)")
        }
        XCTAssertNil(try? CIMDDocument.client(from: Data("[]".utf8), url: Self.url, now: Date(), maxAge: nil,
                                               inactivity: 1).get())
        XCTAssertNotNil(try? Self.client(Self.document(["token_endpoint_auth_method": "none"])).get())
    }

    func testTheMaxAgeOfACacheControlHeader() {
        XCTAssertEqual(CIMDDocument.maxAge(cacheControl: "public, max-age=600"), 600)
        XCTAssertEqual(CIMDDocument.maxAge(cacheControl: "Max-Age = 5"), 5)
        XCTAssertNil(CIMDDocument.maxAge(cacheControl: "no-cache"))
        XCTAssertNil(CIMDDocument.maxAge(cacheControl: nil))
    }

    // MARK: - The authorize flow

    func testNothingIsFetchedOrRedirectedBeforeTheOwnerApproves() throws {
        try fixture.metadata.serve(Self.document())
        let asked = fixture.get(OAuthMetadata.authorizePath, query: OAuthTestServer.authorizeParameters(Self.request))
        XCTAssertNotNil(OAuthTestServer.handle(in: asked), "the request is stored and its browser sent to its page")
        let page = fixture.follow(asked)
        XCTAssertEqual(page.status, 200)
        let html = String(decoding: page.body, as: UTF8.self)
        XCTAssertTrue(html.contains("claude.ai"), "the page shows the client's host")
        XCTAssertNil(page.headers["Location"])

        let denied = fixture.refuse(Self.request)
        XCTAssertNil(denied.headers["Location"], "an unconfirmed redirect URI is never followed, not even to deny")
        let invalid = fixture.get(OAuthMetadata.authorizePath, query: OAuthTestServer.authorizeParameters(
            Self.request.merging(["response_type": "token"]) { _, given in given }))
        XCTAssertEqual(invalid.status, 400)
        XCTAssertNil(invalid.headers["Location"], "an error for an unconfirmed client is a page")
        XCTAssertTrue(fixture.metadata.fetched.isEmpty, "nothing is fetched before the owner approves")
    }

    func testApprovingFetchesTheDocumentStoresTheClientAndIssuesACode() throws {
        try fixture.metadata.serve(Self.document())
        let approved = fixture.approve(Self.request)
        XCTAssertEqual(approved.status, 303)
        XCTAssertEqual(fixture.metadata.fetched.map(\.absoluteString), [Self.url])
        let code = try XCTUnwrap(OAuthTestServer.redirectParameters(approved)["code"])
        XCTAssertEqual(fixture.exchange(code, ["client_id": Self.url, "redirect_uri": Self.callback]).status, 200)
        let stored = try XCTUnwrap(fixture.context.clients.client(id: Self.url))
        XCTAssertEqual(stored.registration, .metadataDocument)

        XCTAssertEqual(fixture.approve(Self.request).status, 303)
        XCTAssertEqual(fixture.metadata.fetched.count, 1, "a fresh stored document is not fetched again")
        let wrongRedirect = fixture.get(OAuthMetadata.authorizePath, query: OAuthTestServer.authorizeParameters(
            ["client_id": Self.url, "redirect_uri": "https://claude.ai/other"]))
        XCTAssertEqual(wrongRedirect.status, 400, "a stored client's redirect URIs are matched exactly")
    }

    func testARedirectTheDocumentDoesNotListOrARefusedDocumentGetsAPage() throws {
        try fixture.metadata.serve(Self.document(["redirect_uris": ["https://claude.ai/elsewhere"]]))
        let unlisted = fixture.approve(Self.request)
        XCTAssertEqual(unlisted.status, 400)
        XCTAssertNil(unlisted.headers["Location"])
        XCTAssertTrue(String(decoding: unlisted.body, as: UTF8.self).contains(
            "<p>This application asked to return to an address its description does not list.</p>"))

        fixture.metadata.answer(.refused("the document URL redirects"))
        XCTAssertEqual(fixture.approve(Self.request).status, 400)
        fixture.metadata.answer(.unreachable("timed out"))
        XCTAssertEqual(fixture.approve(Self.request).status, 503)
        XCTAssertNil(fixture.context.clients.client(id: Self.url), "nothing was stored")
    }

    func testAStaleRowIsFetchedAgainAndKeptWhenItsHostIsDown() throws {
        try fixture.metadata.serve(Self.document(), maxAge: 60)
        XCTAssertEqual(fixture.approve(Self.request).status, 303)
        fixture.clock.advance(61)
        try fixture.metadata.serve(Self.document(["client_name": "Claude (renamed)"]))
        XCTAssertEqual(fixture.approve(Self.request).status, 303)
        XCTAssertEqual(fixture.metadata.fetched.count, 2)
        XCTAssertEqual(fixture.context.clients.client(id: Self.url)?.name, "Claude (renamed)")

        fixture.clock.advance(TimeInterval(TimingConstants.oauthMetadataDocumentLifetimeSeconds))
        fixture.metadata.answer(.unreachable("connection refused"))
        XCTAssertEqual(fixture.approve(Self.request).status, 303, "the stored row keeps serving while its host is down")
        fixture.metadata.answer(.refused("HTTP 404"))
        XCTAssertEqual(fixture.approve(Self.request).status, 400, "a document that is gone is refused")
    }

    func testADocumentNeverRewritesAnotherKindOfClient() throws {
        try fixture.context.clients.add(OAuthTestServer.publicClient(id: "https://claude.ai/registered",
                                                                     redirects: [Self.callback]))
        let document = try Self.client(Self.document(["client_id": "https://claude.ai/registered"]))
        XCTAssertNil(try? document.get(), "the document names another URL")
        let rewrite = OAuthClient(
            clientID: "https://claude.ai/registered", name: "x", registration: .metadataDocument, authMethod: .none,
            secretHash: nil, grantTypes: [.authorizationCode], redirectURIs: [Self.callback], createdAt: Date())
        XCTAssertThrowsError(try fixture.context.clients.storeMetadataDocument(rewrite))
        XCTAssertEqual(fixture.context.clients.client(id: "https://claude.ai/registered")?.registration, .dynamic)
    }

    func testThePendingCapDoesNotHoldBackAnOwnerApprovedDocument() throws {
        for index in 0..<TimingConstants.oauthMaxPendingRegistrationsPerAddress {
            var pending = OAuthTestServer.publicClient(id: "mirroir-dcr-\(index)", redirects: [Self.callback])
            pending.expiresAt = fixture.clock.now + 3_600
            try fixture.context.clients.add(pending)
        }
        try fixture.metadata.serve(Self.document())
        XCTAssertEqual(fixture.approve(Self.request).status, 303)
    }
}
