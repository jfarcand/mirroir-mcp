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
// ABOUTME: Tests for POST /oauth/token with authorization_code and refresh_token: single-use codes, PKCE, rotation, replay.
// ABOUTME: Checks each RFC 6749 error code and status, and that every answer is uncacheable JSON.

import XCTest
@testable import mirroir_mcp

final class OAuthTokenEndpointTests: XCTestCase {

    private var fixture: OAuthTestServer!

    override func setUpWithError() throws {
        fixture = try OAuthTestServer()
    }

    override func tearDown() {
        fixture = nil
    }

    private var mcp: ResourceIdentifier { fixture.mcp.identifier }

    private func refresh(_ token: String, _ overrides: [String: String?] = [:]) -> HTTPResponse {
        var fields = ["grant_type": "refresh_token", "refresh_token": token, "client_id": OAuthTestServer.publicClientID]
        for (name, value) in overrides { fields[name] = value }
        return fixture.post(OAuthMetadata.tokenPath, fields, origin: nil)
    }

    private func isValid(_ token: String, for resource: ResourceIdentifier? = nil) -> Bool {
        if case .valid = fixture.server.verify(bearer: token, for: resource ?? mcp) { return true }
        return false
    }

    // MARK: - authorization_code

    func testACodeBecomesAnAccessAndARefreshToken() throws {
        let response = fixture.exchange(try fixture.code())
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(response.headers["Cache-Control"], "no-store")
        XCTAssertEqual(response.headers["Pragma"], "no-cache")
        let body = try OAuthTestServer.json(response)
        XCTAssertEqual(body["token_type"] as? String, "Bearer")
        XCTAssertEqual(body["expires_in"] as? Int, 3_600)
        XCTAssertEqual(body["scope"] as? String, "mcp offline_access")
        let access = try XCTUnwrap(body["access_token"] as? String)
        XCTAssertTrue(access.hasPrefix(OAuthSecret.Kind.accessToken.rawValue))
        XCTAssertTrue((body["refresh_token"] as? String)?.hasPrefix(OAuthSecret.Kind.refreshToken.rawValue) ?? false)
        XCTAssertTrue(isValid(access))
        XCTAssertFalse(isValid(access, for: fixture.rfb.identifier), "bound to the one resource authorized")
    }

    func testACodeWorksOnceAndItsReplayRevokesTheGrant() throws {
        let code = try fixture.code()
        let first = try OAuthTestServer.json(fixture.exchange(code))
        let access = try XCTUnwrap(first["access_token"] as? String)
        let replay = fixture.exchange(code)
        XCTAssertEqual(replay.status, 400)
        XCTAssertEqual(try OAuthTestServer.error(replay), "invalid_grant")
        XCTAssertFalse(isValid(access), "the replay withdrew the grant the code made")
        XCTAssertEqual(refresh(try XCTUnwrap(first["refresh_token"] as? String)).status, 400)
    }

    func testAWrongVerifierSpendsTheCode() throws {
        let code = try fixture.code()
        let wrong = fixture.exchange(code, ["code_verifier": String(repeating: "x", count: 43)])
        XCTAssertEqual(try OAuthTestServer.error(wrong), "invalid_grant")
        XCTAssertEqual(try OAuthTestServer.error(fixture.exchange(code)), "invalid_grant",
                       "PKCE is checked after the code is spent")
    }

    func testTheCodeIsBoundToItsClientAndRedirect() throws {
        let code = try fixture.code()
        try fixture.context.clients.add(OAuthTestServer.publicClient(id: "other", redirects: [OAuthTestServer.redirectURI]))
        XCTAssertEqual(try OAuthTestServer.error(fixture.exchange(code, ["client_id": "other"])), "invalid_grant")
        XCTAssertEqual(try OAuthTestServer.error(fixture.exchange(code, ["redirect_uri": OAuthTestServer.loopbackRedirect])),
                       "invalid_grant")
        XCTAssertEqual(fixture.exchange(code).status, 200, "a mismatch does not spend the code")
    }

    func testACodeExpiresAfterAMinute() throws {
        let code = try fixture.code()
        fixture.clock.advance(61)
        XCTAssertEqual(try OAuthTestServer.error(fixture.exchange(code)), "invalid_grant")
    }

    func testAResourceSentWithTheCodeMustBeTheAuthorizedOne() throws {
        let other = fixture.exchange(try fixture.code(), ["resource": "https://phone.example.com/rfb"])
        XCTAssertEqual(try OAuthTestServer.error(other), "invalid_target")
        let unserved = fixture.exchange(try fixture.code(), ["resource": "https://elsewhere.example/mcp"])
        XCTAssertEqual(try OAuthTestServer.error(unserved), "invalid_target")
        XCTAssertEqual(fixture.exchange(try fixture.code(), ["resource": "https://phone.example.com/mcp"]).status, 200)
    }

    func testMissingParametersAreInvalidRequest() throws {
        for missing in ["code", "redirect_uri", "code_verifier"] {
            let response = fixture.exchange(try fixture.code(), [missing: nil])
            XCTAssertEqual(response.status, 400, missing)
            XCTAssertEqual(try OAuthTestServer.error(response), "invalid_request", missing)
        }
    }

    // MARK: - refresh_token

    func testARefreshRotatesBothTokensInOneResponse() throws {
        let first = try OAuthTestServer.json(fixture.exchange(try fixture.code()))
        let oldRefresh = try XCTUnwrap(first["refresh_token"] as? String)
        let response = refresh(oldRefresh)
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(response.headers["Cache-Control"], "no-store")
        let second = try OAuthTestServer.json(response)
        let newRefresh = try XCTUnwrap(second["refresh_token"] as? String)
        XCTAssertNotEqual(newRefresh, oldRefresh)
        XCTAssertTrue(isValid(try XCTUnwrap(second["access_token"] as? String)))
        XCTAssertEqual(refresh(newRefresh).status, 200)
    }

    func testAReusedRefreshTokenRevokesTheWholeFamily() throws {
        let first = try OAuthTestServer.json(fixture.exchange(try fixture.code()))
        let oldRefresh = try XCTUnwrap(first["refresh_token"] as? String)
        let second = try OAuthTestServer.json(refresh(oldRefresh))
        let replay = refresh(oldRefresh)
        XCTAssertEqual(replay.status, 400)
        XCTAssertEqual(try OAuthTestServer.error(replay), "invalid_grant")
        XCTAssertFalse(isValid(try XCTUnwrap(second["access_token"] as? String)))
        XCTAssertFalse(isValid(try XCTUnwrap(first["access_token"] as? String)))
        XCTAssertEqual(try OAuthTestServer.error(refresh(try XCTUnwrap(second["refresh_token"] as? String))),
                       "invalid_grant", "the newest token of the family is gone too")
    }

    func testRefreshMayNarrowTheScopeButNotWidenOrMoveIt() throws {
        let first = try OAuthTestServer.json(fixture.exchange(try fixture.code()))
        let token = try XCTUnwrap(first["refresh_token"] as? String)
        XCTAssertEqual(try OAuthTestServer.error(refresh(token, ["scope": "mcp viewer"])), "invalid_scope")
        XCTAssertEqual(try OAuthTestServer.error(refresh(token, ["scope": "mcp  x"])), "invalid_scope")
        XCTAssertEqual(try OAuthTestServer.error(refresh(token, ["resource": "https://phone.example.com/rfb"])),
                       "invalid_target")
        let narrowed = try OAuthTestServer.json(refresh(token, ["scope": "mcp"]))
        XCTAssertEqual(narrowed["scope"] as? String, "mcp", "the refused attempts did not spend the token")
    }

    func testAnUnknownRefreshTokenOrAnotherClientsIsInvalidGrant() throws {
        XCTAssertEqual(try OAuthTestServer.error(refresh("mirroir_rt_unknown")), "invalid_grant")
        let first = try OAuthTestServer.json(fixture.exchange(try fixture.code()))
        try fixture.context.clients.add(OAuthTestServer.publicClient(id: "other", redirects: [OAuthTestServer.redirectURI]))
        XCTAssertEqual(try OAuthTestServer.error(refresh(try XCTUnwrap(first["refresh_token"] as? String),
                                                         ["client_id": "other"])), "invalid_grant")
    }

    // MARK: - Request shape

    func testTheRequestShapeIsChecked() throws {
        let get = fixture.get(OAuthMetadata.tokenPath)
        XCTAssertEqual(get.status, 405)
        XCTAssertEqual(get.headers["Allow"], "POST")

        let json = fixture.server.respond(to: HTTPRequest(
            method: "POST", path: OAuthMetadata.tokenPath, headers: ["content-type": "application/json"],
            body: Data("{}".utf8)), peer: OAuthTestServer.peer)
        XCTAssertEqual(try OAuthTestServer.error(json), "invalid_request")

        let duplicate = fixture.server.respond(to: HTTPRequest(
            method: "POST", path: OAuthMetadata.tokenPath, headers: ["content-type": OAuthHTTP.formMediaType],
            body: Data("grant_type=a&grant_type=b&client_id=x".utf8)), peer: OAuthTestServer.peer)
        XCTAssertEqual(try OAuthTestServer.error(duplicate), "invalid_request")

        let noGrant = fixture.post(OAuthMetadata.tokenPath, ["client_id": OAuthTestServer.publicClientID])
        XCTAssertEqual(try OAuthTestServer.error(noGrant), "invalid_request")
        let unknownGrant = fixture.post(OAuthMetadata.tokenPath, ["client_id": OAuthTestServer.publicClientID,
                                                                  "grant_type": "password"])
        XCTAssertEqual(try OAuthTestServer.error(unknownGrant), "unsupported_grant_type")
        let control = fixture.post(OAuthMetadata.tokenPath, ["client_id": OAuthTestServer.publicClientID,
                                                             "grant_type": "refresh_token", "refresh_token": "a\nb"])
        XCTAssertEqual(try OAuthTestServer.error(control), "invalid_request")
    }

    func testAPublicClientMayNotUseClientCredentials() throws {
        let response = fixture.post(OAuthMetadata.tokenPath, ["client_id": OAuthTestServer.publicClientID,
                                                              "grant_type": "client_credentials"])
        XCTAssertEqual(response.status, 400)
        XCTAssertEqual(try OAuthTestServer.error(response), "unauthorized_client")
    }

    func testAPublicClientPresentingASecretIsRefused() throws {
        let response = fixture.exchange(try fixture.code(), ["client_secret": "guess"])
        XCTAssertEqual(response.status, 400)
        XCTAssertEqual(try OAuthTestServer.error(response), "invalid_client")
        XCTAssertNil(response.headers["WWW-Authenticate"], "no header was used, so no 401 challenge")
    }

    func testAnUnknownClientIsInvalidClient() throws {
        let response = fixture.exchange(try fixture.code(), ["client_id": "nobody"])
        XCTAssertEqual(response.status, 400)
        XCTAssertEqual(try OAuthTestServer.error(response), "invalid_client")
        let missing = fixture.exchange(try fixture.code(), ["client_id": nil])
        XCTAssertEqual(try OAuthTestServer.error(missing), "invalid_request")
    }
}
