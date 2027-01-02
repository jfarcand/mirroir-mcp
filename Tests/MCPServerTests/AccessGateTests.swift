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
// ABOUTME: Tests for the access gate both protected routes share: the static serve token and OAuth access tokens,
// ABOUTME: their 401 challenges, and how /mcp and the viewer's /rfb upgrade carry the credential to the gate.

import HelperLib
import XCTest
@testable import mirroir_mcp

/// A stand-in for the token store, which is the authorization boundary: it
/// knows a fixed set of tokens, each bound to one resource, so the gate's
/// handling of a valid, unknown and wrong-audience token can be driven
/// without an authorization server.
private final class FixedTokenVerifier: AccessTokenVerifying, @unchecked Sendable {
    let grants: [String: AccessGrantSummary]
    init(_ grants: [String: AccessGrantSummary]) { self.grants = grants }

    func verify(bearer: String, for resource: ResourceIdentifier) -> TokenVerdict {
        guard let grant = grants[bearer], grant.resource == resource else { return .invalid }
        return .valid(grant)
    }

    func rules(for grantID: String) -> CallerRules { .chosen }

    func onRevoke(_ hook: @escaping @Sendable (String) -> Void) {}
}

final class AccessGateTests: XCTestCase {

    private let serveToken = String(repeating: "ab", count: 32)
    private let accessToken = "mirroir_at_" + String(repeating: "Zz-_", count: 11)
    private let mcpResource = ResourceIdentifier("https://phone.example.com/mcp")
    private let rfbResource = ResourceIdentifier("https://phone.example.com/rfb")
    private let metadataURL = URL(string: "https://phone.example.com/.well-known/oauth-protected-resource/mcp")

    private func grant(_ resource: ResourceIdentifier) -> AccessGrantSummary {
        AccessGrantSummary(grantID: "g1", clientID: "https://claude.ai/client", scope: ["mcp"],
                           resource: resource, expiresAt: Date(timeIntervalSince1970: 2_000_000_000))
    }

    private func oauthGate(for resource: ResourceIdentifier, scope: String = "mcp") throws -> AccessGate {
        let mcp = try XCTUnwrap(mcpResource)
        return AccessGate(credential: .oauth(
            verifier: FixedTokenVerifier([accessToken: grant(mcp)]), resource: resource,
            metadataURL: try XCTUnwrap(metadataURL), scope: scope))
    }

    private var challenge: String {
        "Bearer resource_metadata=\"https://phone.example.com/.well-known/oauth-protected-resource/mcp\", scope=\"mcp\""
    }

    // MARK: - The gate

    func testTheServeTokenGateAdmitsOnlyItsToken() {
        let gate = AccessGate(credential: .serveToken(serveToken))
        XCTAssertEqual(gate.admit(bearer: serveToken), .admitted(nil))
        XCTAssertEqual(gate.admit(bearer: nil), .refused(challenge: "Bearer"))
        XCTAssertEqual(gate.admit(bearer: serveToken + "a"), .refused(challenge: "Bearer"))
        XCTAssertEqual(gate.admit(bearer: accessToken), .refused(challenge: "Bearer"))
    }

    func testTheOAuthGateAdmitsATokenForItsResourceAndNamesTheGrant() throws {
        let mcp = try XCTUnwrap(mcpResource)
        XCTAssertEqual(try oauthGate(for: mcp).admit(bearer: accessToken), .admitted(grant(mcp)))
    }

    func testTheOAuthGateChallengesAMissingTokenWithoutAnError() throws {
        let gate = try oauthGate(for: try XCTUnwrap(mcpResource))
        XCTAssertEqual(gate.admit(bearer: nil), .refused(challenge: challenge))
    }

    func testTheOAuthGateRefusesAnUnknownTokenAndAnotherResourcesToken() throws {
        let invalid = AccessVerdict.refused(challenge: challenge + ", error=\"invalid_token\"")
        XCTAssertEqual(try oauthGate(for: try XCTUnwrap(mcpResource)).admit(bearer: "mirroir_at_unknown"), invalid)
        XCTAssertEqual(try oauthGate(for: try XCTUnwrap(rfbResource)).admit(bearer: accessToken), invalid,
                       "a token issued for /mcp is not good for /rfb")
        XCTAssertEqual(try oauthGate(for: try XCTUnwrap(mcpResource)).admit(bearer: serveToken), invalid,
                       "the static token is never an access token")
    }

    // MARK: - The routes

    private func mcpRequest(authorization: String?) -> HTTPRequest {
        var headers = ["content-type": "application/json"]
        headers["authorization"] = authorization
        return HTTPRequest(method: "POST", path: MCPHTTPEndpoint.path, headers: headers, body: Data())
    }

    func testMCPSendsTheOAuthChallengeOfItsGate() throws {
        let config = MCPHTTPEndpoint.Config(gate: try oauthGate(for: try XCTUnwrap(mcpResource)), allowedOrigins: [])
        let missing = MCPHTTPEndpoint.refusalBeforeBody(mcpRequest(authorization: nil), config: config, report: .ignored)
        XCTAssertEqual(missing?.status, 401)
        XCTAssertEqual(missing?.headers["WWW-Authenticate"], challenge)
        let wrong = MCPHTTPEndpoint.refusalBeforeBody(mcpRequest(authorization: "Bearer nope"), config: config, report: .ignored)
        XCTAssertEqual(wrong?.headers["WWW-Authenticate"], challenge + ", error=\"invalid_token\"")
        XCTAssertNil(MCPHTTPEndpoint.refusalBeforeBody(mcpRequest(authorization: "Bearer " + accessToken),
                                                       config: config, report: .ignored))
    }

    func testMCPKeepsTheBareChallengeForTheServeToken() {
        let config = MCPHTTPEndpoint.Config(gate: AccessGate(credential: .serveToken(serveToken)), allowedOrigins: [])
        let refusal = MCPHTTPEndpoint.refusalBeforeBody(mcpRequest(authorization: "Bearer x"), config: config, report: .ignored)
        XCTAssertEqual(refusal?.status, 401)
        XCTAssertEqual(refusal?.headers["WWW-Authenticate"], "Bearer")
        XCTAssertEqual(String(decoding: refusal?.body ?? Data(), as: UTF8.self),
                       "Send the header Authorization: Bearer <token>.\n")
    }

    private func upgrade(protocols: String) -> HTTPRequest {
        HTTPRequest(method: "GET", path: ViewerUpgradeCheck.socketPath, headers: [
            "host": "localhost:8766", "origin": "http://localhost:8766", "upgrade": "websocket",
            "connection": "Upgrade", "sec-websocket-version": "13",
            "sec-websocket-key": "dGhlIHNhbXBsZSBub25jZQ==", "sec-websocket-protocol": protocols,
        ], body: Data())
    }

    func testTheViewerUpgradeCarriesABase64URLAccessTokenToItsGate() throws {
        let mcp = try XCTUnwrap(mcpResource)
        let config = ViewerEndpointConfig(port: 8766, gate: try oauthGate(for: mcp), allowedOrigins: [])
        let offered = "\(ViewerUpgradeCheck.protocolName), \(ViewerUpgradeCheck.tokenPrefix)\(accessToken)"
        XCTAssertEqual(ViewerUpgradeCheck.judge(upgrade(protocols: offered), config: config),
                       .upgrade(acceptKey: "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=",
                                authority: ViewerSessionAuthority(grantID: "g1", bearer: accessToken)),
                       "the session keeps the token and grant it was opened with")
    }

    func testASessionAuthorityNeverShowsItsToken() {
        let authority = ViewerSessionAuthority(grantID: "g1", bearer: accessToken)
        XCTAssertFalse("\(authority)".contains(accessToken))
        XCTAssertFalse(String(reflecting: authority).contains(accessToken))
        XCTAssertTrue("\(authority)".contains("g1"))
    }

    func testTheTokenEntryIsExtractedWholeForTheGateToJudge() {
        let prefix = ViewerUpgradeCheck.tokenPrefix
        XCTAssertEqual(ViewerUpgradeCheck.presentedToken(["mirroir.rfb", prefix + "aB9-_"]), "aB9-_")
        XCTAssertEqual(ViewerUpgradeCheck.presentedToken([prefix + serveToken]), serveToken)
        XCTAssertEqual(ViewerUpgradeCheck.presentedToken([prefix + "a.b~c+d"]), "a.b~c+d",
                       "every subprotocol-name character reaches the gate")
        XCTAssertEqual(ViewerUpgradeCheck.presentedToken([prefix + "first", prefix + "second"]), "first")
        XCTAssertEqual(ViewerUpgradeCheck.presentedToken([prefix]), "")
        XCTAssertNil(ViewerUpgradeCheck.presentedToken(["mirroir.rfb"]))
    }

    func testTheViewerAndTheMCPEndpointTakeEachTheirOwnToken() throws {
        let access = ViewerFixtures.access(admitting: "browser")
        let config = ViewerEndpointConfig(port: 8766, gate: AccessGate(credential: .viewer(access)), allowedOrigins: [])
        func judged(_ token: String) -> ViewerUpgradeCheck.Verdict {
            ViewerUpgradeCheck.judge(upgrade(
                protocols: "\(ViewerUpgradeCheck.protocolName), \(ViewerUpgradeCheck.tokenPrefix)\(token)"), config: config)
        }
        XCTAssertEqual(judged("browser"), .upgrade(acceptKey: "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="))
        guard case .refuse(let refused) = judged(ViewerFixtures.serveToken) else {
            return XCTFail("the serve token opened the viewer")
        }
        XCTAssertEqual(refused.status, 401)
        XCTAssertEqual(AccessGate(credential: .serveToken(ViewerFixtures.serveToken)).admit(bearer: "browser"),
                       .refused(challenge: "Bearer"), "a browser let into the viewer cannot call the tools")
    }
}
