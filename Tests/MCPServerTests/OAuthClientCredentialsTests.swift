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
// ABOUTME: Tests for the client_credentials grant of owner-made machine clients and for POST /oauth/revoke (RFC 7009).
// ABOUTME: Covers client_secret_basic and client_secret_post, the 401 Basic challenge, resource and scope, and revocation.

import XCTest
@testable import mirroir_mcp

final class OAuthClientCredentialsTests: XCTestCase {

    private var fixture: OAuthTestServer!
    private var machine: (id: String, secret: String) = ("", "")

    override func setUpWithError() throws {
        fixture = try OAuthTestServer()
        machine = try fixture.addMachineClient()
    }

    override func tearDown() {
        fixture = nil
    }

    private func token(_ fields: [String: String] = [:], basic: Bool = true) -> HTTPResponse {
        var form = ["grant_type": "client_credentials", "resource": "https://phone.example.com/mcp", "scope": "mcp"]
        form.merge(fields) { _, given in given }
        var headers: [String: String] = [:]
        if basic {
            headers["authorization"] = OAuthTestServer.basic(machine.id, machine.secret)
        } else {
            form["client_id"] = form["client_id"] ?? machine.id
            form["client_secret"] = form["client_secret"] ?? machine.secret
        }
        return fixture.post(OAuthMetadata.tokenPath, form, headers: headers, origin: nil)
    }

    private func accessToken(_ response: HTTPResponse) throws -> String {
        try XCTUnwrap(try OAuthTestServer.json(response)["access_token"] as? String)
    }

    // MARK: - The grant

    func testBasicAuthenticationGetsAnAccessTokenAndNoRefreshToken() throws {
        let response = token()
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(response.headers["Cache-Control"], "no-store")
        let body = try OAuthTestServer.json(response)
        XCTAssertNil(body["refresh_token"])
        XCTAssertEqual(body["scope"] as? String, "mcp")
        XCTAssertEqual(body["token_type"] as? String, "Bearer")
        XCTAssertEqual(body["expires_in"] as? Int, 3_600)
        guard case .valid(let grant) = fixture.server.verify(bearer: try accessToken(response),
                                                             for: fixture.mcp.identifier) else {
            return XCTFail("the token admits the client to /mcp")
        }
        XCTAssertEqual(grant.clientID, machine.id)
        XCTAssertEqual(fixture.server.verify(bearer: try accessToken(response), for: fixture.rfb.identifier),
                       .invalid, "and to nothing else")
    }

    func testPostAuthenticationWorksToo() throws {
        let response = token(basic: false)
        XCTAssertEqual(response.status, 200)
    }

    func testAPercentEncodedBasicSecretIsDecoded() throws {
        let encoded = machine.secret.replacingOccurrences(of: "_", with: "%5F")
        let response = fixture.post(OAuthMetadata.tokenPath, ["grant_type": "client_credentials"],
                                    headers: ["authorization": OAuthTestServer.basic(machine.id, encoded)], origin: nil)
        XCTAssertEqual(response.status, 200)
    }

    func testTheResourceAndScopeDefaultToTheFirstResource() throws {
        let response = fixture.post(OAuthMetadata.tokenPath, ["grant_type": "client_credentials"],
                                    headers: ["authorization": OAuthTestServer.basic(machine.id, machine.secret)],
                                    origin: nil)
        guard case .valid = fixture.server.verify(bearer: try accessToken(response), for: fixture.mcp.identifier)
        else { return XCTFail("bound to /mcp") }
    }

    func testAnotherServedResourceGetsItsOwnScope() throws {
        let response = token(["resource": "https://phone.example.com/rfb", "scope": "viewer"])
        guard case .valid = fixture.server.verify(bearer: try accessToken(response), for: fixture.rfb.identifier)
        else { return XCTFail("bound to /rfb") }
    }

    func testAResourceOrScopeNotServedIsRefused() throws {
        XCTAssertEqual(try OAuthTestServer.error(token(["resource": "https://elsewhere.example/mcp"])), "invalid_target")
        XCTAssertEqual(try OAuthTestServer.error(token(["scope": "viewer"])), "invalid_scope")
        XCTAssertEqual(try OAuthTestServer.error(token(["scope": "mcp offline_access"])), "invalid_scope",
                       "no refresh token, so no offline_access")
        XCTAssertEqual(try OAuthTestServer.error(token(["scope": "mcp viewer"])), "invalid_scope")
    }

    // MARK: - Client authentication

    func testAWrongBasicSecretIs401WithABasicChallenge() throws {
        let response = fixture.post(OAuthMetadata.tokenPath, ["grant_type": "client_credentials"],
                                    headers: ["authorization": OAuthTestServer.basic(machine.id, "wrong")], origin: nil)
        XCTAssertEqual(response.status, 401)
        XCTAssertEqual(response.headers["WWW-Authenticate"], "Basic realm=\"mirroir\"")
        XCTAssertEqual(try OAuthTestServer.error(response), "invalid_client")
    }

    func testAWrongPostSecretIs400InvalidClient() throws {
        let response = token(["client_secret": "wrong"], basic: false)
        XCTAssertEqual(response.status, 400)
        XCTAssertNil(response.headers["WWW-Authenticate"])
        XCTAssertEqual(try OAuthTestServer.error(response), "invalid_client")
    }

    func testAConfidentialClientWithoutItsSecretIsRefused() throws {
        let response = fixture.post(OAuthMetadata.tokenPath, ["grant_type": "client_credentials",
                                                              "client_id": machine.id], origin: nil)
        XCTAssertEqual(try OAuthTestServer.error(response), "invalid_client")
    }

    func testCredentialsSentTwoWaysAreRefused() throws {
        let both = token(["client_secret": machine.secret])
        XCTAssertEqual(both.status, 400)
        XCTAssertEqual(try OAuthTestServer.error(both), "invalid_request")
        let mismatch = token(["client_id": "someone-else"])
        XCTAssertEqual(mismatch.status, 401)
        XCTAssertEqual(try OAuthTestServer.error(mismatch), "invalid_client")
    }

    func testAMalformedBasicHeaderIsInvalidRequest() throws {
        for header in ["Basic !!!", "Basic " + Data("no-colon".utf8).base64EncodedString(),
                       "Basic " + Data(":secret".utf8).base64EncodedString(), "Basic"] {
            let response = fixture.post(OAuthMetadata.tokenPath, ["grant_type": "client_credentials"],
                                        headers: ["authorization": header], origin: nil)
            XCTAssertEqual(try OAuthTestServer.error(response), "invalid_request", header)
        }
    }

    func testAMachineClientMayNotUseTheCodeFlow() throws {
        let response = token(["grant_type": "authorization_code", "code": "x", "redirect_uri": "x",
                              "code_verifier": String(repeating: "a", count: 43)])
        XCTAssertEqual(try OAuthTestServer.error(response), "unauthorized_client")
    }

    func testRemovingTheClientStopsItsTokensAndItsAuthentication() throws {
        let issued = try accessToken(token())
        let cli = try OAuthClientStore(directory: fixture.directory)
        XCTAssertTrue(try cli.remove(id: machine.id))
        fixture.clock.advance(1)
        XCTAssertEqual(fixture.server.verify(bearer: issued, for: fixture.mcp.identifier), .invalid)
        XCTAssertEqual(token().status, 401)
    }

    // MARK: - Revocation

    private func revoke(_ token: String, basic: Bool = true) -> HTTPResponse {
        var form = ["token": token]
        var headers: [String: String] = [:]
        if basic {
            headers["authorization"] = OAuthTestServer.basic(machine.id, machine.secret)
        } else {
            form["client_id"] = OAuthTestServer.publicClientID
        }
        return fixture.post(OAuthMetadata.revokePath, form, headers: headers, origin: nil)
    }

    func testRevokingAMachineTokenWithdrawsOnlyIt() throws {
        let first = try accessToken(token())
        let second = try accessToken(token())
        let response = revoke(first)
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(response.headers["Cache-Control"], "no-store")
        XCTAssertEqual(fixture.server.verify(bearer: first, for: fixture.mcp.identifier), .invalid)
        guard case .valid = fixture.server.verify(bearer: second, for: fixture.mcp.identifier) else {
            return XCTFail("the other token stays")
        }
    }

    func testRevokingAnyTokenOfAGrantWithdrawsTheGrant() throws {
        let issued = try OAuthTestServer.json(fixture.exchange(try fixture.code()))
        let access = try XCTUnwrap(issued["access_token"] as? String)
        let refresh = try XCTUnwrap(issued["refresh_token"] as? String)
        XCTAssertEqual(revoke(access, basic: false).status, 200)
        XCTAssertEqual(fixture.server.verify(bearer: access, for: fixture.mcp.identifier), .invalid)
        let reuse = fixture.post(OAuthMetadata.tokenPath, ["grant_type": "refresh_token", "refresh_token": refresh,
                                                           "client_id": OAuthTestServer.publicClientID], origin: nil)
        XCTAssertEqual(try OAuthTestServer.error(reuse), "invalid_grant")
    }

    func testRevokingARefreshTokenFiresTheRevokeHook() throws {
        let revoked = RevokedGrants()
        fixture.server.onRevoke { revoked.add($0) }
        let issued = try OAuthTestServer.json(fixture.exchange(try fixture.code()))
        XCTAssertEqual(revoke(try XCTUnwrap(issued["refresh_token"] as? String), basic: false).status, 200)
        XCTAssertEqual(revoked.values.count, 1)
        XCTAssertTrue(revoked.values.first?.hasPrefix("grant-") ?? false)
    }

    func testAnUnknownTokenIsAnsweredOKAndAnotherClientsIsRefused() throws {
        XCTAssertEqual(revoke("mirroir_at_unknown").status, 200)
        let issued = try OAuthTestServer.json(fixture.exchange(try fixture.code()))
        let response = revoke(try XCTUnwrap(issued["access_token"] as? String))
        XCTAssertEqual(response.status, 400)
        XCTAssertEqual(try OAuthTestServer.error(response), "unauthorized_client")
    }

    func testRevocationAuthenticatesTheClientAndNeedsAToken() throws {
        let wrong = fixture.post(OAuthMetadata.revokePath, ["token": "x"],
                                 headers: ["authorization": OAuthTestServer.basic(machine.id, "bad")], origin: nil)
        XCTAssertEqual(wrong.status, 401)
        let missing = fixture.post(OAuthMetadata.revokePath, [:],
                                   headers: ["authorization": OAuthTestServer.basic(machine.id, machine.secret)],
                                   origin: nil)
        XCTAssertEqual(try OAuthTestServer.error(missing), "invalid_request")
        XCTAssertEqual(fixture.get(OAuthMetadata.revokePath).status, 405)
    }
}

/// Collects grant ids from a revoke hook.
private final class RevokedGrants: @unchecked Sendable {
    private let lock = NSLock()
    private var collected: [String] = []
    func add(_ value: String) { lock.withLock { collected.append(value) } }
    var values: [String] { lock.withLock { collected } }
}
