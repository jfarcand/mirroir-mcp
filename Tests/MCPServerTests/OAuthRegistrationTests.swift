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
// ABOUTME: Dynamic client registration at /oauth/register: public and confidential clients, the code flow only,
// ABOUTME: the pending cap, expiry of unused registrations, the default client_uri, and the registered client in use.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class OAuthRegistrationTests: XCTestCase {

    private var fixture: OAuthTestServer!

    override func setUpWithError() throws {
        fixture = try OAuthTestServer()
    }

    override func tearDown() {
        fixture = nil
    }

    private func register(_ body: [String: Any], contentType: String = "application/json") throws -> HTTPResponse {
        let data = try JSONSerialization.data(withJSONObject: body)
        return fixture.server.respond(
            to: HTTPRequest(method: "POST", path: OAuthMetadata.registerPath,
                            headers: ["content-type": contentType], body: data),
            peer: OAuthTestServer.peer)
    }

    private func registered(_ body: [String: Any]) throws -> [String: Any] {
        let response = try register(body)
        XCTAssertEqual(response.status, 201, String(decoding: response.body, as: UTF8.self))
        XCTAssertEqual(response.headers["Cache-Control"], "no-store")
        return try OAuthTestServer.json(response)
    }

    private static let redirect = "http://127.0.0.1:33418/callback"

    // MARK: - Registration

    func testAPublicClientRegistersWithNoSecretAndTheCodeFlowGrants() throws {
        let body = try registered(["redirect_uris": [Self.redirect], "token_endpoint_auth_method": "none",
                                   "client_name": "Claude Code", "grant_types": ["authorization_code", "refresh_token"]])
        let id = try XCTUnwrap(body["client_id"] as? String)
        XCTAssertTrue(id.hasPrefix(OAuthRegistration.clientIDPrefix))
        XCTAssertNil(body["client_secret"])
        XCTAssertEqual(body["token_endpoint_auth_method"] as? String, "none")
        XCTAssertEqual(body["grant_types"] as? [String], ["authorization_code", "refresh_token"])
        XCTAssertEqual(body["response_types"] as? [String], ["code"])
        XCTAssertEqual(body["redirect_uris"] as? [String], [Self.redirect])
        XCTAssertEqual(body["client_name"] as? String, "Claude Code")
        XCTAssertEqual(body["client_uri"] as? String, OAuthTestServer.issuer, "a missing client_uri gets the server's")
        XCTAssertNotNil(body["client_id_issued_at"] as? Int)
        let stored = try XCTUnwrap(fixture.context.clients.client(id: id))
        XCTAssertEqual(stored.registration, .dynamic)
        XCTAssertFalse(stored.isConfidential)
        XCTAssertTrue(stored.isPending)
        XCTAssertFalse(stored.mayUse(.clientCredentials))
    }

    func testARegistrationNamingNoMethodIsConfidentialWithASecretShownOnce() throws {
        let body = try registered(["redirect_uris": ["https://app.example.org/cb"], "client_uri": "https://app.example.org"])
        XCTAssertEqual(body["token_endpoint_auth_method"] as? String, "client_secret_basic")
        let secret = try XCTUnwrap(body["client_secret"] as? String)
        XCTAssertTrue(secret.hasPrefix(OAuthSecret.Kind.clientSecret.rawValue))
        XCTAssertNotNil(body["client_secret_expires_at"] as? Int)
        XCTAssertEqual(body["client_uri"] as? String, "https://app.example.org")
        let stored = try XCTUnwrap(fixture.context.clients.client(id: try XCTUnwrap(body["client_id"] as? String)))
        XCTAssertEqual(stored.secretHash, OAuthSecret.hash(secret), "only the hash is kept")
        XCTAssertEqual(stored.name, "app.example.org", "a client without a name is named by its redirect host")
    }

    func testRegistrationsThatAskForMoreThanTheCodeFlowAreRefused() throws {
        let refusals: [([String: Any], String)] = [
            (["redirect_uris": [Self.redirect], "grant_types": ["client_credentials"]], "invalid_client_metadata"),
            (["redirect_uris": [Self.redirect], "grant_types": ["authorization_code", "implicit"]], "invalid_client_metadata"),
            (["redirect_uris": [Self.redirect], "response_types": ["token"]], "invalid_client_metadata"),
            (["redirect_uris": [Self.redirect], "token_endpoint_auth_method": "private_key_jwt"], "invalid_client_metadata"),
            (["redirect_uris": [Self.redirect], "client_name": "tab\tname"], "invalid_client_metadata"),
            (["redirect_uris": [Self.redirect], "client_uri": 7], "invalid_client_metadata"),
            (["redirect_uris": []], "invalid_redirect_uri"),
            (["client_name": "no redirects"], "invalid_redirect_uri"),
            (["redirect_uris": ["http://app.example.org/cb"]], "invalid_redirect_uri"),
            (["redirect_uris": ["https://app.example.org/cb#x"]], "invalid_redirect_uri"),
            (["redirect_uris": ["https://*.example.org/cb"]], "invalid_redirect_uri"),
            (["redirect_uris": Array(repeating: Self.redirect, count: TimingConstants.oauthMaxRedirectURIs + 1)],
             "invalid_redirect_uri"),
        ]
        for (body, code) in refusals {
            let response = try register(body)
            XCTAssertEqual(response.status, 400, "\(body)")
            XCTAssertEqual(try OAuthTestServer.error(response), code, "\(body)")
        }
        XCTAssertEqual(fixture.context.clients.all().map(\.clientID), [OAuthTestServer.publicClientID],
                       "nothing was stored beside the fixture's own client")
    }

    func testOnlyAJSONPostIsAccepted() throws {
        XCTAssertEqual(try register(["redirect_uris": [Self.redirect]], contentType: OAuthHTTP.formMediaType).status, 400)
        XCTAssertEqual(fixture.get(OAuthMetadata.registerPath).status, 405)
        let notAnObject = fixture.server.respond(
            to: HTTPRequest(method: "POST", path: OAuthMetadata.registerPath,
                            headers: ["content-type": "application/json; charset=utf-8"], body: Data("[1]".utf8)),
            peer: OAuthTestServer.peer)
        XCTAssertEqual(try OAuthTestServer.error(notAnObject), "invalid_client_metadata")
    }

    // MARK: - Limits

    func testAnAddressPastItsShareForgetsItsOldestInsteadOfRefusing() throws {
        var ids: [String] = []
        for _ in 0..<TimingConstants.oauthMaxPendingRegistrationsPerAddress {
            ids.append(try XCTUnwrap(try registered(["redirect_uris": [Self.redirect],
                                                     "token_endpoint_auth_method": "none"])["client_id"] as? String))
            fixture.clock.advance(1)
        }
        try fixture.context.clients.recordUse(id: ids[0])
        XCTAssertEqual(try register(["redirect_uris": [Self.redirect], "token_endpoint_auth_method": "none"]).status, 201,
                       "an authorized registration no longer counts as waiting")
        XCTAssertNotNil(fixture.context.clients.client(id: ids[1]), "there was room: nothing was forgotten")
        let next = try register(["redirect_uris": [Self.redirect], "token_endpoint_auth_method": "none"])
        XCTAssertEqual(next.status, 201, "an address past its share forgets its own oldest instead of refusing")
        XCTAssertNotNil(fixture.context.clients.client(id: ids[0]), "an authorized registration is never forgotten")
        XCTAssertNil(fixture.context.clients.client(id: ids[1]), "the oldest waiting registration made room")
        XCTAssertNotNil(fixture.context.clients.client(id: ids[2]))
        let waiting = fixture.context.clients.all().filter(\.isPending)
        XCTAssertEqual(waiting.count, TimingConstants.oauthMaxPendingRegistrationsPerAddress)
    }

    func testAnUnauthorizedRegistrationIsForgottenAfterADayAndAnUnusedOneAfterItsInactivity() throws {
        let pending = try XCTUnwrap(try registered(["redirect_uris": [Self.redirect],
                                                    "token_endpoint_auth_method": "none"])["client_id"] as? String)
        let used = try XCTUnwrap(try registered(["redirect_uris": [Self.redirect],
                                                 "token_endpoint_auth_method": "none"])["client_id"] as? String)
        try fixture.context.clients.recordUse(id: used)
        fixture.clock.advance(TimeInterval(TimingConstants.oauthPendingRegistrationLifetimeSeconds))
        XCTAssertNil(fixture.context.clients.client(id: pending))
        XCTAssertNotNil(fixture.context.clients.client(id: used))
        fixture.clock.advance(TimeInterval(TimingConstants.oauthClientInactivityLifetimeSeconds))
        XCTAssertNil(fixture.context.clients.client(id: used))

        _ = try registered(["redirect_uris": [Self.redirect], "token_endpoint_auth_method": "none"])
        let file = try String(contentsOfFile: fixture.directory + "/" + OAuthStateFile.clientsFileName, encoding: .utf8)
        XCTAssertFalse(file.contains(pending), "a write drops the clients that are gone")
        XCTAssertFalse(file.contains(used))
    }

    func testRegistrationIsRateLimitedPerAddress() throws {
        let fixture = try OAuthTestServer(limiter: OAuthRateLimiter(limits: [.register: 1], now: { 0 }))
        let request = HTTPRequest(method: "POST", path: OAuthMetadata.registerPath,
                                  headers: ["content-type": "application/json"],
                                  body: Data(#"{"redirect_uris":["http://127.0.0.1/cb"]}"#.utf8))
        XCTAssertEqual(fixture.server.respond(to: request, peer: OAuthTestServer.peer).status, 201)
        XCTAssertEqual(fixture.server.respond(to: request, peer: OAuthTestServer.peer).status, 429)
    }

    // MARK: - The registered client in use

    func testARegisteredPublicClientRunsTheCodeFlowAndIsMarkedAuthorized() throws {
        let id = try XCTUnwrap(try registered(["redirect_uris": [OAuthTestServer.redirectURI],
                                               "token_endpoint_auth_method": "none"])["client_id"] as? String)
        let code = try fixture.code(["client_id": id])
        let exchanged = fixture.exchange(code, ["client_id": id])
        XCTAssertEqual(exchanged.status, 200)
        let stored = try XCTUnwrap(fixture.context.clients.client(id: id))
        XCTAssertNotNil(stored.authorizedAt)
        XCTAssertFalse(stored.isPending)

        let presentingASecret = fixture.exchange(try fixture.code(["client_id": id]),
                                                 ["client_id": id, "client_secret": "mirroir_cs_guess"])
        XCTAssertEqual(try OAuthTestServer.error(presentingASecret), "invalid_client",
                       "a public client that presents a secret is refused")
    }

    func testARegisteredConfidentialClientMustAuthenticateAtTheTokenEndpoint() throws {
        let body = try registered(["redirect_uris": [OAuthTestServer.redirectURI],
                                   "token_endpoint_auth_method": "client_secret_post"])
        let id = try XCTUnwrap(body["client_id"] as? String)
        let secret = try XCTUnwrap(body["client_secret"] as? String)
        XCTAssertEqual(try OAuthTestServer.error(fixture.exchange(try fixture.code(["client_id": id]), ["client_id": id])),
                       "invalid_client")
        let exchanged = fixture.exchange(try fixture.code(["client_id": id]), ["client_id": id, "client_secret": secret])
        XCTAssertEqual(exchanged.status, 200)

        let machineGrant = fixture.post(OAuthMetadata.tokenPath, [
            "grant_type": "client_credentials", "client_id": id, "client_secret": secret,
        ], origin: nil)
        XCTAssertEqual(try OAuthTestServer.error(machineGrant), "unauthorized_client",
                       "a self-registered client never gets client_credentials")
    }
}
