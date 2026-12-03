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
// ABOUTME: The viewer page's built-in OAuth client: the socket's resource is reserved to it and it gets nothing else,
// ABOUTME: CORS on /oauth/token for the public origin only, and revocation closing the sessions opened under a grant.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class OAuthViewerClientTests: XCTestCase {

    private static let origin = "https://phone.example.com"
    private static let page = origin + "/viewer/"
    private static let verifier = String(repeating: "v1ewer-", count: 7)

    private var directory = ""
    private var ownerKey = ""
    private var server: LocalAuthorizationServer!

    override func setUpWithError() throws {
        directory = NSTemporaryDirectory() + "oauth-viewer-" + UUID().uuidString
        ownerKey = OwnerKey.generate()
        try OwnerKey.store(ownerKey, in: directory)
        let publicURL = try PublicURL(Self.origin)
        XCTAssertEqual(PublicServe.viewerPageURL(for: publicURL), Self.page)
        server = try LocalAuthorizationServer(
            issuer: try XCTUnwrap(URL(string: Self.origin)),
            resources: PublicServe.resources(for: publicURL, viewer: true), directory: directory,
            owner: OwnerKeyAuthenticator(directory: directory, throttles: PeerAuthThrottles(maxPeers: 16) {
                AuthThrottle(baseDelay: 0, maxDelay: 0, maxPending: 1)
            }),
            builtInClients: [OAuthClient.viewer(redirectURI: Self.page)],
            limiter: OAuthRateLimiter(limits: [:]))
    }

    override func tearDown() {
        server = nil
        try? FileManager.default.removeItem(atPath: directory)
    }

    private func post(_ path: String, _ fields: [String: String], origin: String? = nil,
                      headers: [String: String] = [:]) -> HTTPResponse {
        var all = ["content-type": OAuthHTTP.formMediaType]
        all["origin"] = origin
        all.merge(headers) { _, given in given }
        return server.respond(to: HTTPRequest(method: "POST", path: path,
                                              headers: all, body: Data(OAuthTestServer.form(fields).utf8)),
                              peer: OAuthTestServer.peer)
    }

    private func authorize(_ overrides: [String: String?] = [:]) -> HTTPResponse {
        var fields: [String: String] = [
            "client_id": OAuthClient.viewerClientID, "redirect_uri": Self.page, "response_type": "code",
            "scope": "viewer", "state": "s", "code_challenge": PKCE.challenge(for: Self.verifier),
            "code_challenge_method": "S256", "resource": Self.origin + "/rfb",
            OwnerKeyAuthenticator.fieldName: ownerKey, OAuthPages.actionField: OAuthPages.approveAction,
        ]
        for (name, value) in overrides { fields[name] = value }
        return post(OAuthMetadata.authorizePath, fields, origin: Self.origin)
    }

    /// The viewer page's whole sign-in: approve, then exchange from the page's origin.
    private func viewerTokens() throws -> [String: Any] {
        let approved = authorize()
        XCTAssertEqual(approved.status, 303)
        let code = try XCTUnwrap(OAuthTestServer.redirectParameters(approved)["code"])
        let exchanged = post(OAuthMetadata.tokenPath, [
            "grant_type": "authorization_code", "code": code, "redirect_uri": Self.page,
            "client_id": OAuthClient.viewerClientID, "code_verifier": Self.verifier,
        ], origin: Self.origin)
        XCTAssertEqual(exchanged.status, 200)
        XCTAssertEqual(exchanged.headers["Access-Control-Allow-Origin"], Self.origin)
        XCTAssertEqual(exchanged.headers["Vary"], "Origin")
        return try OAuthTestServer.json(exchanged)
    }

    private var rfb: ResourceIdentifier { ResourceIdentifier(Self.origin + "/rfb")! }
    private var mcp: ResourceIdentifier { ResourceIdentifier(Self.origin + "/mcp")! }

    // MARK: - The built-in client

    func testTheViewerPageSignsInAndItsTokenOpensTheSocketOnly() throws {
        let tokens = try viewerTokens()
        let access = try XCTUnwrap(tokens["access_token"] as? String)
        XCTAssertNotNil(tokens["refresh_token"])
        guard case .valid(let grant) = server.verify(bearer: access, for: rfb) else {
            return XCTFail("the built-in client's token does not verify")
        }
        XCTAssertEqual(grant.clientID, OAuthClient.viewerClientID)
        XCTAssertEqual(server.verify(bearer: access, for: mcp), .invalid)

        let refreshed = post(OAuthMetadata.tokenPath, [
            "grant_type": "refresh_token", "refresh_token": try XCTUnwrap(tokens["refresh_token"] as? String),
            "client_id": OAuthClient.viewerClientID,
        ], origin: Self.origin)
        XCTAssertEqual(refreshed.status, 200)
    }

    func testTheViewerClientGetsNoOtherResourceAndNamesItsOwnByDefault() throws {
        let toMCP = authorize(["resource": Self.origin + "/mcp", "scope": "mcp"])
        XCTAssertEqual(try OAuthTestServer.redirectParameters(toMCP)["error"], "invalid_target")
        XCTAssertEqual(authorize(["resource": nil]).status, 303, "with no resource named it gets its own")
        XCTAssertEqual(authorize(["redirect_uri": Self.origin + "/elsewhere/"]).status, 400)
        XCTAssertNil(authorize(["redirect_uri": "https://evil.example/viewer/"]).headers["Location"])
    }

    func testNoOtherClientGetsATokenForTheSocket() throws {
        try server.context.clients.add(OAuthTestServer.publicClient(redirects: [OAuthTestServer.redirectURI]))
        let other = authorize(["client_id": OAuthTestServer.publicClientID, "redirect_uri": OAuthTestServer.redirectURI])
        XCTAssertEqual(try OAuthTestServer.redirectParameters(other)["error"], "invalid_target")

        let machine = OAuthClient.machine(named: "ci", now: Date())
        try server.context.clients.add(machine.client)
        let basic = ["authorization": OAuthTestServer.basic(machine.client.clientID, machine.secret)]
        let refused = post(OAuthMetadata.tokenPath, ["grant_type": "client_credentials",
                                                     "resource": Self.origin + "/rfb"], headers: basic)
        XCTAssertEqual(try OAuthTestServer.error(refused), "invalid_target")
        let allowed = post(OAuthMetadata.tokenPath, ["grant_type": "client_credentials"], headers: basic)
        XCTAssertEqual(allowed.status, 200, "a machine client gets /mcp")
    }

    func testTheBuiltInClientIsNeverStoredRemovedOrReplaced() throws {
        XCTAssertEqual(server.context.clients.client(id: OAuthClient.viewerClientID)?.registration, .builtIn)
        XCTAssertTrue(server.context.clients.all().isEmpty)
        XCTAssertFalse(try server.context.clients.remove(id: OAuthClient.viewerClientID))
        XCTAssertThrowsError(try server.context.clients.add(OAuthTestServer.publicClient(
            id: OAuthClient.viewerClientID, redirects: ["https://evil.example/"])))
    }

    func testTheTokenEndpointIsReadableFromThePublicOriginOnly() throws {
        let foreign = post(OAuthMetadata.tokenPath, ["grant_type": "refresh_token", "refresh_token": "x",
                                                     "client_id": OAuthClient.viewerClientID],
                           origin: "https://evil.example")
        XCTAssertNil(foreign.headers["Access-Control-Allow-Origin"])
        XCTAssertEqual(foreign.headers["Vary"], "Origin")
        let revoke = post(OAuthMetadata.revokePath, ["token": "x", "client_id": OAuthClient.viewerClientID],
                          origin: Self.origin)
        XCTAssertNil(revoke.headers["Access-Control-Allow-Origin"], "CORS is for /oauth/token only")
    }

    // MARK: - Revocation reaches live sessions

    func testRevokingAGrantFromTheOtherProcessReachesTheHooks() throws {
        let tokens = try viewerTokens()
        let access = try XCTUnwrap(tokens["access_token"] as? String)
        guard case .valid(let grant) = server.verify(bearer: access, for: rfb) else { return XCTFail("no grant") }
        let revoked = Revoked()
        server.onRevoke { revoked.add($0) }

        let listing = try AuthCommand.perform(.listGrants, directory: directory)
        XCTAssertTrue(listing.contains(grant.grantID), listing)
        XCTAssertTrue(listing.contains(OAuthClient.viewerClientID))
        XCTAssertTrue(try AuthCommand.perform(.revoke(grantID: grant.grantID), directory: directory)
            .contains(grant.grantID))
        XCTAssertTrue(waitUntil {
            self.server.noticeExternalRevocations()
            return revoked.ids == [grant.grantID]
        }, "a revocation made by `auth revoke` is noticed without any request")
        XCTAssertEqual(server.verify(bearer: access, for: rfb), .invalid)
    }

    /// Grant ids the hook was told about.
    private final class Revoked: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [String] = []
        func add(_ id: String) { lock.withLock { seen.append(id) } }
        var ids: [String] { lock.withLock { seen } }
    }

    func testTheHubClosesTheSessionsOfARevokedGrantOnly() throws {
        let hub = ViewerFixtures.hub(stream: FedFrameStream(), caller: RecordingToolCaller())
        let revokedTransport = InMemoryTransport()
        let keptTransport = InMemoryTransport()
        for (transport, grant) in [(revokedTransport, "grant-a"), (keptTransport, "grant-b")] {
            let session = try RFBClientSession(hub: hub, transport: transport, auth: .preAuthenticatedToken,
                                               kind: "web", throttle: nil,
                                               authority: ViewerSessionAuthority(grantID: grant, bearer: "t-" + grant))
            session.start()
            XCTAssertTrue(transport.waitStarted())
        }
        hub.revoke(grantID: "grant-a")
        XCTAssertTrue(waitUntil { revokedTransport.isClosed })
        XCTAssertFalse(keptTransport.isClosed)
    }
}
