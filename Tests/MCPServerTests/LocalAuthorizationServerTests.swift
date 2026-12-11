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
// ABOUTME: Tests for the authorization-server facade: routing, both well-known documents, rate limits, setup errors,
// ABOUTME: and the OAuth AccessGate backed by the real token store, with its RFC 9728 challenge and strict audience.

import XCTest
@testable import mirroir_mcp

final class LocalAuthorizationServerTests: XCTestCase {

    private var fixture: OAuthTestServer!

    override func setUpWithError() throws {
        fixture = try OAuthTestServer()
    }

    override func tearDown() {
        fixture = nil
    }

    // MARK: - Metadata

    func testAuthorizationServerMetadataHasExactlyTheAdvertisedFields() throws {
        let response = fixture.get(OAuthMetadata.authorizationServerPath)
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(response.headers["Access-Control-Allow-Origin"], "*")
        XCTAssertEqual(response.headers["Cache-Control"], "max-age=300")
        let body = try OAuthTestServer.json(response)
        XCTAssertEqual(Set(body.keys), [
            "issuer", "authorization_endpoint", "token_endpoint", "revocation_endpoint",
            "response_types_supported", "response_modes_supported", "grant_types_supported",
            "token_endpoint_auth_methods_supported", "revocation_endpoint_auth_methods_supported",
            "code_challenge_methods_supported", "scopes_supported", "authorization_response_iss_parameter_supported",
            "registration_endpoint", "client_id_metadata_document_supported",
        ])
        XCTAssertEqual(body["registration_endpoint"] as? String, "https://phone.example.com/oauth/register")
        XCTAssertEqual(body["client_id_metadata_document_supported"] as? Bool, true)
        XCTAssertEqual(body["issuer"] as? String, "https://phone.example.com")
        XCTAssertEqual(body["authorization_endpoint"] as? String, "https://phone.example.com/oauth/authorize")
        XCTAssertEqual(body["token_endpoint"] as? String, "https://phone.example.com/oauth/token")
        XCTAssertEqual(body["revocation_endpoint"] as? String, "https://phone.example.com/oauth/revoke")
        XCTAssertEqual(body["response_types_supported"] as? [String], ["code"])
        XCTAssertEqual(body["grant_types_supported"] as? [String],
                       ["authorization_code", "refresh_token", "client_credentials"])
        XCTAssertEqual(body["token_endpoint_auth_methods_supported"] as? [String],
                       ["none", "client_secret_basic", "client_secret_post"])
        XCTAssertEqual(body["code_challenge_methods_supported"] as? [String], ["S256"])
        XCTAssertEqual(body["scopes_supported"] as? [String], ["mcp", "viewer", "offline_access"])
        XCTAssertEqual(body["authorization_response_iss_parameter_supported"] as? Bool, true)
        XCTAssertFalse(String(decoding: response.body, as: UTF8.self).contains("\\/"), "slashes are not escaped")
    }

    func testProtectedResourceMetadataIsServedAtTheRootAndPathInserted() throws {
        for path in [OAuthMetadata.protectedResourcePath, "/.well-known/oauth-protected-resource/mcp"] {
            let body = try OAuthTestServer.json(fixture.get(path))
            XCTAssertEqual(body["resource"] as? String, "https://phone.example.com/mcp", path)
            XCTAssertEqual(body["authorization_servers"] as? [String], ["https://phone.example.com"])
            XCTAssertEqual(body["scopes_supported"] as? [String], ["mcp"], "offline_access is not a resource scope")
            XCTAssertEqual(body["bearer_methods_supported"] as? [String], ["header"])
            XCTAssertEqual(body["resource_name"] as? String, "mirroir")
        }
        let viewer = try OAuthTestServer.json(fixture.get("/.well-known/oauth-protected-resource/rfb"))
        XCTAssertEqual(viewer["resource"] as? String, "https://phone.example.com/rfb")
        XCTAssertEqual(viewer["scopes_supported"] as? [String], ["viewer"])
    }

    func testMetadataIsReadOnly() {
        let response = fixture.post(OAuthMetadata.authorizationServerPath, [:])
        XCTAssertEqual(response.status, 405)
        XCTAssertEqual(response.headers["Allow"], "GET")
    }

    // MARK: - Routing

    func testItOwnsOnlyItsPaths() {
        for path in [OAuthMetadata.authorizationServerPath, OAuthMetadata.protectedResourcePath,
                     "/.well-known/oauth-protected-resource/mcp", "/.well-known/oauth-protected-resource/rfb",
                     "/oauth/authorize", "/oauth/token", "/oauth/revoke", "/oauth/register"] {
            XCTAssertTrue(fixture.server.owns(path: path), path)
        }
        for path in ["/mcp", "/.well-known/oauth-protected-resource/other", "/oauth/token/",
                     "/.well-known/openid-configuration"] {
            XCTAssertFalse(fixture.server.owns(path: path), path)
        }
        XCTAssertEqual(fixture.get("/mcp").status, 404)
        XCTAssertEqual(fixture.server.issuer.absoluteString, "https://phone.example.com")
    }

    func testEachEndpointIsRateLimitedPerAddress() throws {
        fixture = try OAuthTestServer(limiter: OAuthRateLimiter(limits: [.metadata: 2, .token: 1], now: { 0 }))
        XCTAssertEqual(fixture.get(OAuthMetadata.authorizationServerPath).status, 200)
        XCTAssertEqual(fixture.get(OAuthMetadata.protectedResourcePath).status, 200)
        let limited = fixture.get(OAuthMetadata.authorizationServerPath)
        XCTAssertEqual(limited.status, 429)
        XCTAssertEqual(limited.headers["Retry-After"], "60")
        XCTAssertEqual(fixture.post(OAuthMetadata.tokenPath, [:]).status, 400)
        XCTAssertEqual(fixture.post(OAuthMetadata.revokePath, [:]).status, 429, "revoke shares the token count")
        XCTAssertEqual(fixture.get(OAuthMetadata.authorizePath).status, 400, "authorize has its own count")
    }

    func testAnOversizedBodyIsRefused() throws {
        let body = Data(repeating: UInt8(ascii: "a"), count: 64 * 1_024 + 1)
        let response = fixture.server.respond(
            to: HTTPRequest(method: "POST", path: OAuthMetadata.tokenPath,
                            headers: ["content-type": OAuthHTTP.formMediaType], body: body),
            peer: OAuthTestServer.peer)
        XCTAssertEqual(response.status, 413)
        XCTAssertEqual(try OAuthTestServer.error(response), "invalid_request")
    }

    func testSetupRefusesABadIssuerOrResources() throws {
        let directory = fixture.directory
        let mcp = fixture.mcp
        let approvals = fixture.approvals.desk.browser
        for issuer in ["https://phone.example.com/path", "http://phone.example.com", "https://"] {
            XCTAssertThrowsError(try LocalAuthorizationServer(
                issuer: try XCTUnwrap(URL(string: issuer)), resources: [mcp], directory: directory,
                approvals: approvals), issuer)
        }
        let issuer = try XCTUnwrap(URL(string: OAuthTestServer.issuer))
        XCTAssertThrowsError(try LocalAuthorizationServer(issuer: issuer, resources: [], directory: directory,
                                                          approvals: approvals)) {
            XCTAssertEqual($0 as? LocalAuthorizationServer.SetupError, .noResource)
        }
        let elsewhere = ProtectedResource(identifier: try XCTUnwrap(ResourceIdentifier("https://other.example/mcp")),
                                          scope: "mcp")
        XCTAssertThrowsError(try LocalAuthorizationServer(issuer: issuer, resources: [elsewhere],
                                                          directory: directory, approvals: approvals)) {
            XCTAssertEqual($0 as? LocalAuthorizationServer.SetupError,
                           .resourceOnAnotherHost("https://other.example/mcp"))
        }
        let trailing = try LocalAuthorizationServer(issuer: try XCTUnwrap(URL(string: "https://Phone.example.com/")),
                                                    resources: [mcp], directory: directory, approvals: approvals)
        XCTAssertEqual(trailing.issuer.absoluteString, "https://phone.example.com", "no trailing slash")
    }

    func testPathsAreExactlyTheRoutes() {
        XCTAssertEqual(fixture.server.paths, [
            "/.well-known/oauth-authorization-server", "/.well-known/oauth-protected-resource",
            "/.well-known/oauth-protected-resource/mcp", "/.well-known/oauth-protected-resource/rfb",
            "/oauth/authorize", "/oauth/authorize/pending", "/oauth/register", "/oauth/revoke", "/oauth/token",
        ])
        for path in fixture.server.paths {
            XCTAssertTrue(fixture.server.owns(path: path), path)
            XCTAssertNotEqual(String(decoding: fixture.get(path).body, as: UTF8.self), "Not found.", path)
        }
        for path in ["/", "/oauth", "/oauth/authorize/", "/oauth/authorize/pending/x", "/oauth/approve", "/mcp"] {
            XCTAssertFalse(fixture.server.owns(path: path), path)
            XCTAssertEqual(fixture.get(path).status, 404, path)
        }
    }

    // MARK: - The gate

    private let challenge =
        "Bearer resource_metadata=\"https://phone.example.com/.well-known/oauth-protected-resource/mcp\", scope=\"mcp\""

    func testTheGateAdmitsATokenForItsResourceOnly() throws {
        let issued = try OAuthTestServer.json(fixture.exchange(try fixture.code()))
        let access = try XCTUnwrap(issued["access_token"] as? String)
        let mcpGate = try XCTUnwrap(fixture.server.gate(for: fixture.mcp))
        let rfbGate = try XCTUnwrap(fixture.server.gate(for: fixture.rfb))
        guard case .admitted(let grant) = mcpGate.admit(bearer: access) else { return XCTFail("admitted") }
        XCTAssertEqual(grant?.clientID, OAuthTestServer.publicClientID)
        XCTAssertEqual(grant?.scope, ["mcp", "offline_access"])
        XCTAssertEqual(rfbGate.admit(bearer: access), .refused(challenge:
            "Bearer resource_metadata=\"https://phone.example.com/.well-known/oauth-protected-resource/rfb\", "
            + "scope=\"viewer\", error=\"invalid_token\""), "strict audience: a /mcp token is not a /rfb token")
    }

    func testTheGateChallengesMissingAndInvalidTokensPointingAtTheMetadata() throws {
        let gate = try XCTUnwrap(fixture.server.gate(for: fixture.mcp))
        XCTAssertEqual(gate.admit(bearer: nil), .refused(challenge: challenge))
        XCTAssertEqual(gate.admit(bearer: "mirroir_at_forged"), .refused(challenge: challenge + ", error=\"invalid_token\""))
        let metadataURL = try XCTUnwrap(OAuthMetadata.protectedResourceURL(for: fixture.mcp.identifier))
        XCTAssertEqual(fixture.get(metadataURL.path).status, 200, "the challenge names a document that is served")
    }

    func testTheGateRefusesATokenOfARevokedGrant() throws {
        let issued = try OAuthTestServer.json(fixture.exchange(try fixture.code()))
        let access = try XCTUnwrap(issued["access_token"] as? String)
        let gate = try XCTUnwrap(fixture.server.gate(for: fixture.mcp))
        _ = fixture.post(OAuthMetadata.revokePath, ["token": access, "client_id": OAuthTestServer.publicClientID],
                         origin: nil)
        XCTAssertEqual(gate.admit(bearer: access), .refused(challenge: challenge + ", error=\"invalid_token\""))
    }

    func testTheMCPEndpointSendsTheChallengeOfTheRealGate() throws {
        let config = MCPHTTPEndpoint.Config(gate: try XCTUnwrap(fixture.server.gate(for: fixture.mcp)),
                                            allowedOrigins: [])
        let request = HTTPRequest(method: "POST", path: MCPHTTPEndpoint.path,
                                  headers: ["content-type": "application/json"], body: Data())
        let refusal = MCPHTTPEndpoint.refusalBeforeBody(request, config: config, report: .ignored)
        XCTAssertEqual(refusal?.status, 401)
        XCTAssertEqual(refusal?.headers["WWW-Authenticate"], challenge)
    }
}
