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
// ABOUTME: Serve's public mode end to end over HTTPS for one client: code+PKCE with the Mac's code typed on the page, /mcp, refresh,
// ABOUTME: revoke, client credentials, the static token, the viewer, a renewed certificate, and the cookie a stored request needs.

import XCTest
import HelperLib
@testable import mirroir_mcp

/// The flows of one client over the public listener: the Mac's code typed on
/// the request's page, client credentials, the static token, the viewer and a renewed certificate.
final class ServeOAuthEndToEndTests: ServeOAuthEndToEndCase {

    // MARK: - Flows

    func testTheCodeFlowWithTheMacsCodeTypedOnThePageThenRefreshAndRevoke() async throws {
        let (challenge, _) = try await listTools(nil)
        XCTAssertEqual(challenge.statusCode, 401)
        XCTAssertEqual(challenge.value(forHTTPHeaderField: "Strict-Transport-Security"),
                       PublicListenerRouter.strictTransportSecurity)
        let header = try XCTUnwrap(challenge.value(forHTTPHeaderField: "WWW-Authenticate"))
        XCTAssertTrue(header.contains("resource_metadata=\"\(origin)/.well-known/oauth-protected-resource/mcp\""), header)

        let (_, prm) = try await send("GET", "/.well-known/oauth-protected-resource/mcp")
        let resource = try XCTUnwrap(JSONSerialization.jsonObject(with: prm) as? [String: Any])
        XCTAssertEqual(resource["resource"] as? String, origin + "/mcp")
        XCTAssertEqual(resource["authorization_servers"] as? [String], [origin])
        let (_, asm) = try await send("GET", OAuthMetadata.authorizationServerPath)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: asm) as? [String: Any])?["issuer"] as? String, origin)

        let (page, _) = try await send("GET", OAuthMetadata.authorizePath + "?" + OAuthTestServer.form(authorizeFields))
        XCTAssertEqual(page.statusCode, 303, "with nobody waiting on the Mac the request is stored all the same")
        let early = try ApprovalSocketOwner(path: ApprovalSocket.path(in: directory))
        XCTAssertEqual(try early.nextList().count, 1, "the wait lists the request asked before it began")
        XCTAssertEqual(try early.refuse(), .refused(count: 1))
        early.close()
        let (posted, _) = try await form(OAuthMetadata.authorizePath, authorizeFields, headers: ["Origin": origin])
        XCTAssertEqual(posted.statusCode, 405, "nothing is ever posted to the authorize endpoint")
        XCTAssertEqual(posted.value(forHTTPHeaderField: "Allow"), "GET")
        let (redirect, _) = try await approve(authorizeFields)
        XCTAssertEqual(redirect.statusCode, 303)
        let location = try XCTUnwrap(redirect.value(forHTTPHeaderField: "Location"))
        let returned = try URLFormCodec.decode(try XCTUnwrap(URLComponents(string: location)?.percentEncodedQuery))
        XCTAssertEqual(returned["iss"], origin)

        let (exchanged, tokens) = try await form(OAuthMetadata.tokenPath, [
            "grant_type": "authorization_code", "code": try XCTUnwrap(returned["code"]),
            "redirect_uri": Self.redirectURI, "client_id": Self.clientID, "code_verifier": Self.verifier])
        XCTAssertEqual(exchanged.statusCode, 200)
        let access = try XCTUnwrap(tokens["access_token"] as? String)
        let refresh = try XCTUnwrap(tokens["refresh_token"] as? String)

        let (listed, body) = try await listTools(access)
        XCTAssertEqual(listed.statusCode, 200)
        XCTAssertNotNil((try JSONSerialization.jsonObject(with: body) as? [String: Any])?["result"])
        let (onLoopback, _) = try await listTools(access, base: "http://127.0.0.1:\(try XCTUnwrap(loopback?.boundPort))")
        XCTAssertEqual(onLoopback.statusCode, 401, "an OAuth token is not the loopback listener's credential")

        let (rotated, renewed) = try await form(OAuthMetadata.tokenPath, [
            "grant_type": "refresh_token", "refresh_token": refresh, "client_id": Self.clientID])
        XCTAssertEqual(rotated.statusCode, 200)
        let fresh = try XCTUnwrap(renewed["access_token"] as? String)
        let newRefresh = try XCTUnwrap(renewed["refresh_token"] as? String)
        XCTAssertNotEqual(newRefresh, refresh)
        let (afterRefresh, _) = try await listTools(fresh)
        XCTAssertEqual(afterRefresh.statusCode, 200)

        let (revoked, _) = try await form(OAuthMetadata.revokePath, ["token": newRefresh, "client_id": Self.clientID])
        XCTAssertEqual(revoked.statusCode, 200)
        let (afterRevoke, _) = try await listTools(fresh)
        XCTAssertEqual(afterRevoke.statusCode, 401)
        XCTAssertTrue(afterRevoke.value(forHTTPHeaderField: "WWW-Authenticate")?.contains("invalid_token") ?? false)
    }

    func testAStoredRequestsPageIsShownOnlyToTheBrowserTheListenerGaveItsCookie() async throws {
        let owner = try ApprovalSocketOwner(path: ApprovalSocket.path(in: directory))
        defer { owner.close() }
        let (asked, _) = try await send("GET", OAuthMetadata.authorizePath + "?" + OAuthTestServer.form(authorizeFields))
        XCTAssertEqual(asked.statusCode, 303)
        let pending = try XCTUnwrap(asked.value(forHTTPHeaderField: "Location"))
        let cookie = try XCTUnwrap(asked.value(forHTTPHeaderField: "Set-Cookie"))
        XCTAssertTrue(cookie.hasPrefix(ApprovalCookie.name + "="), "the listener sends the cookie")
        for attribute in ["Path=/", "Secure", "HttpOnly", "SameSite=Lax"] {
            XCTAssertTrue(cookie.contains("; " + attribute), attribute)
        }

        // Someone who learned the page's address asks from a client of their own, which holds no cookie.
        let root = try XCTUnwrap(TLSIdentityLoader.parseCertificates(certificates.text("root.pem")).first)
        let stranger = URLSession(configuration: .ephemeral, delegate: AnchoredSessionDelegate(anchor: root),
                                  delegateQueue: nil)
        defer { stranger.invalidateAndCancel() }
        let (strangersPage, answer) = try await stranger.data(from: try XCTUnwrap(URL(string: origin + pending)))
        XCTAssertEqual((answer as? HTTPURLResponse)?.statusCode, 404)
        XCTAssertFalse(ApprovalPageText.asksForACode(String(decoding: strangersPage, as: UTF8.self)))

        // The client that was redirected kept the cookie and sends it back by itself.
        let (page, html) = try await send("GET", pending)
        XCTAssertEqual(page.statusCode, 200)
        XCTAssertTrue(ApprovalPageText.asksForACode(String(decoding: html, as: UTF8.self)))
    }

    func testAMachineClientUsesClientCredentials() async throws {
        let machine = OAuthClient.machine(named: "ci", now: Date())
        try XCTUnwrap(publicServe).authorization.context.clients.add(machine.client)
        let basic = OAuthTestServer.basic(machine.client.clientID, machine.secret)
        let (issued, body) = try await form(OAuthMetadata.tokenPath, [
            "grant_type": "client_credentials", "resource": origin + MCPHTTPEndpoint.path, "scope": "mcp",
        ], headers: ["Authorization": basic])
        XCTAssertEqual(issued.statusCode, 200)
        XCTAssertNil(body["refresh_token"])
        let access = try XCTUnwrap(body["access_token"] as? String)
        let (listed, _) = try await listTools(access)
        XCTAssertEqual(listed.statusCode, 200)
    }

    func testTheStaticServeTokenIsRefusedHereAndAcceptedOnLoopback() async throws {
        let (refused, _) = try await listTools(serveToken)
        XCTAssertEqual(refused.statusCode, 401)
        let (accepted, _) = try await listTools(serveToken, base: "http://127.0.0.1:\(try XCTUnwrap(loopback?.boundPort))")
        XCTAssertEqual(accepted.statusCode, 200)
    }

    func testAnotherHostNameIsMisdirected() async throws {
        let (response, _) = try await send("GET", OAuthMetadata.authorizationServerPath, headers: ["Host": "rebound.example"])
        XCTAssertEqual(response.statusCode, 421)
    }

    func testTheViewerPageIsServedUnderViewer() async throws {
        let (page, body) = try await send("GET", PublicListenerRouter.viewerPrefix + "/")
        XCTAssertEqual(page.statusCode, 200)
        XCTAssertEqual([UInt8](body), ViewerAssets.files["/"]?.bytes)
        XCTAssertEqual(page.value(forHTTPHeaderField: "Content-Security-Policy"), ViewerHTTPRoutes.contentSecurityPolicy)
        let (script, _) = try await send("GET", PublicListenerRouter.viewerPrefix + "/app.js")
        XCTAssertEqual(script.statusCode, 200)
        let (signIn, module) = try await send("GET", PublicListenerRouter.viewerPrefix + "/oauth.js")
        XCTAssertEqual(signIn.statusCode, 200)
        XCTAssertEqual([UInt8](module), ViewerAssets.files["/oauth.js"]?.bytes)
        let (bare, _) = try await send("GET", PublicListenerRouter.viewerPrefix)
        XCTAssertEqual(bare.statusCode, 302)
        XCTAssertEqual(bare.value(forHTTPHeaderField: "Location"), PublicListenerRouter.viewerPrefix + "/")
        let (root, _) = try await send("GET", "/")
        XCTAssertEqual(root.statusCode, 404)
    }

    func testARenewedCertificateIsServedByTheRunningListener() async throws {
        let renewal = try TLSTestCertificates()
        defer { renewal.remove() }
        try renewal.makeChain()
        for (source, target) in [("fullchain.pem", "fullchain.pem"), ("leaf.key", "leaf.key")] {
            let staged = certificates.path(target + ".new")
            try FileManager.default.copyItem(atPath: renewal.path(source), toPath: staged)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged)
            XCTAssertEqual(rename(staged, certificates.path(target)), 0)
        }
        XCTAssertEqual(try XCTUnwrap(publicServe).watcher.check(), .reloaded)

        let client = try TLSTestClient(port: port)
        let renewed = try TLSIdentityLoader.load(certificatePath: renewal.path("fullchain.pem"),
                                                 keyPath: renewal.path("leaf.key"))
        XCTAssertEqual(client.leaf.map(SecCertificateCopyData), SecCertificateCopyData(renewed.leaf))
        client.send("GET \(OAuthMetadata.authorizationServerPath) HTTP/1.1\r\nHost: localhost:\(port)\r\n\r\n")
        XCTAssertTrue(client.readUntilClosed().hasPrefix("HTTP/1.1 200 "), "the listener serves on after the swap")
    }

    func testTheViewerSocketTakesAViewerTokenFromThePublicOriginOnly() async throws {
        let viewerToken = try await viewerToken()

        XCTAssertTrue(try upgrade(origin: origin, token: viewerToken).hasPrefix("HTTP/1.1 101 "))
        XCTAssertTrue(try upgrade(origin: "https://evil.example", token: viewerToken).hasPrefix("HTTP/1.1 403 "))
        XCTAssertTrue(try upgrade(origin: "http://localhost:\(port)", token: viewerToken).hasPrefix("HTTP/1.1 403 "))
        XCTAssertTrue(try upgrade(origin: origin, token: serveToken).hasPrefix("HTTP/1.1 401 "))

        let (mcpToken, _) = try await listTools(viewerToken)
        XCTAssertEqual(mcpToken.statusCode, 401, "a viewer token is not an /mcp token")
    }
}
