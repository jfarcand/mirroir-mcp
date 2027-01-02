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
// ABOUTME: Serve's public mode end to end for the clients that enrol themselves (DCR, a metadata document), the remote target,
// ABOUTME: and what a revoked grant closes: over HTTPS, with the approval typed on the real socket.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class ServeOAuthEndToEndClientTests: ServeOAuthEndToEndCase {

    // MARK: - Clients that enrol themselves, and the remote target

    func testARegisteredClientRunsTheCodeFlow() async throws {
        var request = URLRequest(url: try XCTUnwrap(URL(string: origin + OAuthMetadata.registerPath)))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "redirect_uris": [Self.redirectURI], "token_endpoint_auth_method": "none", "client_name": "Registered"])
        let (data, response) = try await session.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 201)
        let registered = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let clientID = try XCTUnwrap(registered["client_id"] as? String)
        XCTAssertNil(registered["client_secret"])

        var approval = authorizeFields
        approval["client_id"] = clientID
        let (redirect, _) = try await approve(approval)
        XCTAssertEqual(redirect.statusCode, 303)
        let location = try XCTUnwrap(redirect.value(forHTTPHeaderField: "Location"))
        let returned = try URLFormCodec.decode(try XCTUnwrap(URLComponents(string: location)?.percentEncodedQuery))
        let (exchanged, tokens) = try await form(OAuthMetadata.tokenPath, [
            "grant_type": "authorization_code", "code": try XCTUnwrap(returned["code"]),
            "redirect_uri": Self.redirectURI, "client_id": clientID, "code_verifier": Self.verifier])
        XCTAssertEqual(exchanged.statusCode, 200)
        let (listed, _) = try await listTools(try XCTUnwrap(tokens["access_token"] as? String))
        XCTAssertEqual(listed.statusCode, 200)
        XCTAssertFalse(try XCTUnwrap(publicServe).authorization.context.clients.client(id: clientID)?.isPending ?? true,
                       "a used registration is no longer pending")
    }

    func testAMetadataDocumentOnALoopbackHostIsRefusedByTheDenyList() async throws {
        let documentURL = "https://localhost/client.json"
        var approval = authorizeFields
        approval["client_id"] = documentURL
        approval["redirect_uri"] = "https://localhost/callback"
        let (refused, body) = try await approve(approval)
        XCTAssertEqual(refused.statusCode, 400)
        XCTAssertNil(refused.value(forHTTPHeaderField: "Location"), "an unconfirmed client gets a page, never a redirect")
        let page = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(page.contains("not public"), page)
        XCTAssertNil(try XCTUnwrap(publicServe).authorization.context.clients.client(id: documentURL))
    }

    func testARemoteTargetWithClientCredentialsListsTheTools() throws {
        let machine = OAuthClient.machine(named: "other-mac", now: Date())
        try XCTUnwrap(publicServe).authorization.context.clients.add(machine.client)
        let config = TargetConfig(type: RemoteTarget.configTypeName, bundleID: nil, processName: nil,
                                  windowTitleContains: nil, url: origin + MCPHTTPEndpoint.path,
                                  clientIDEnv: "XR_ID", clientSecretEnv: "XR_SECRET")
        let target = try RemoteTarget.make(config: config, name: "xr").get()
        let environment = ["XR_ID": machine.client.clientID, "XR_SECRET": machine.secret]
        let transport = URLSessionRemoteTransport(session: session)
        let listed = try target.request(method: "tools/list", environment: environment, transport: transport).get()
        guard case .array? = listed["tools"] else { return XCTFail("no tools/list result: \(listed)") }

        XCTAssertTrue(try XCTUnwrap(publicServe).authorization.context.clients.remove(id: machine.client.clientID))
        guard case .failure(let error) = target.request(method: "tools/list", environment: environment,
                                                        transport: transport) else {
            return XCTFail("a removed client still reached /mcp")
        }
        XCTAssertTrue(error.message.contains("invalid_client"), error.message)
    }

    func testRevokingAGrantFromTheCommandLineClosesItsViewerSocket() async throws {
        let viewerToken = try await viewerToken()
        let client = try TLSTestClient(port: port)
        defer { client.close() }
        client.send("GET /rfb HTTP/1.1\r\nHost: localhost:\(port)\r\nOrigin: \(origin)\r\nUpgrade: websocket\r\n"
            + "Connection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
            + "Sec-WebSocket-Protocol: \(ViewerUpgradeCheck.protocolName), \(ViewerUpgradeCheck.tokenPrefix)\(viewerToken)\r\n\r\n")
        XCTAssertTrue(client.readSome().hasPrefix("HTTP/1.1 101 "))

        XCTAssertTrue(try AuthCommand.perform(.revoke(grantID: nil), directory: directory).hasPrefix("Revoked"))
        let started = Date()
        _ = client.readUntilClosed()
        XCTAssertLessThan(Date().timeIntervalSince(started), TLSTestClient.timeout / 2,
                          "serve noticed the revocation and closed the socket, with no request in between")
    }

    func testThePublicModeCloserNeverClosesALoopbackViewerOrVNCSession() async throws {
        // A loopback /rfb session opened with a viewer token, with the authority the upgrade check gives it.
        let loopbackToken = "loopback-viewer-token"
        let loopbackGate = AccessGate(credential: .viewer(ViewerFixtures.access(admitting: loopbackToken)))
        let upgrade = HTTPRequest(method: "GET", path: ViewerUpgradeCheck.socketPath, headers: [
            "host": "localhost:8766", "origin": "http://localhost:8766", "upgrade": "websocket",
            "connection": "Upgrade", "sec-websocket-version": "13", "sec-websocket-key": "dGhlIHNhbXBsZSBub25jZQ==",
            "sec-websocket-protocol": "\(ViewerUpgradeCheck.protocolName), \(ViewerUpgradeCheck.tokenPrefix)\(loopbackToken)",
        ], body: Data())
        let config = ViewerEndpointConfig(port: 8766, gate: loopbackGate, allowedOrigins: [])
        guard case .upgrade(_, let authority) = ViewerUpgradeCheck.judge(upgrade, config: config) else {
            return XCTFail("the viewer token does not open the loopback socket")
        }
        XCTAssertNil(authority, "a loopback session has no OAuth authority")
        let loopbackPipe = InMemoryTransport()
        try RFBClientSession(hub: viewerHub, transport: loopbackPipe, auth: .preAuthenticatedToken, kind: "web",
                             throttle: nil, principal: .browser(isStillLetIn: { true })).start()
        XCTAssertTrue(loopbackPipe.waitStarted())
        XCTAssertEqual(try loopbackPipe.read(12), Array("RFB 003.008\n".utf8), "attached, then greeted")

        // A native VNC session, authenticated so it is attached to the hub as the VNC listener's are.
        let vncPipe = InMemoryTransport()
        try RFBClientSession(hub: viewerHub, transport: vncPipe, auth: .vncPassword(ViewerFixtures.password),
                             kind: "vnc", throttle: AuthThrottle(baseDelay: 0.01, maxDelay: 0.02),
                             principal: .owner).start()
        XCTAssertTrue(vncPipe.waitStarted())
        XCTAssertEqual(try vncPipe.read(12), Array("RFB 003.008\n".utf8))
        vncPipe.deliver(Array("RFB 003.008\n".utf8))
        XCTAssertEqual(try vncPipe.read(2), [1, RFBSecurityType.vncAuthentication.rawValue])
        vncPipe.deliver([RFBSecurityType.vncAuthentication.rawValue])
        vncPipe.deliver(try RFBVNCAuth.response(challenge: try vncPipe.read(16), password: ViewerFixtures.password))
        XCTAssertEqual(try vncPipe.read(4), [0, 0, 0, 0], "SecurityResult OK")

        // The control: an OAuth socket in the same hub, revoked, is closed by the running 1-second closer.
        let viewerToken = try await viewerToken()
        let client = try TLSTestClient(port: port)
        defer { client.close() }
        client.send("GET /rfb HTTP/1.1\r\nHost: localhost:\(port)\r\nOrigin: \(origin)\r\nUpgrade: websocket\r\n"
            + "Connection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
            + "Sec-WebSocket-Protocol: \(ViewerUpgradeCheck.protocolName), \(ViewerUpgradeCheck.tokenPrefix)\(viewerToken)\r\n\r\n")
        XCTAssertTrue(client.readSome().hasPrefix("HTTP/1.1 101 "))
        XCTAssertTrue(try AuthCommand.perform(.revoke(grantID: nil), directory: directory).hasPrefix("Revoked"))
        let started = Date()
        _ = client.readUntilClosed()
        XCTAssertLessThan(Date().timeIntervalSince(started), TLSTestClient.timeout / 2, "the closer ran and closed it")

        // More passes: the timer's own, then explicit ones with the public listener's gate.
        let rfb = try XCTUnwrap(publicServe?.authorization.context.resources.first {
            $0.identifier.canonical.hasSuffix(ViewerUpgradeCheck.socketPath) })
        let gate = try XCTUnwrap(publicServe?.authorization.gate(for: rfb))
        XCTAssertFalse(waitUntil(timeout: TimeInterval(TimingConstants.oauthStateReloadIntervalSeconds) * 2.5) {
            loopbackPipe.isClosed || vncPipe.isClosed
        }, "the running closer passes over both sessions")
        for _ in 0..<3 { viewerHub.closeSessions(failing: gate) }
        XCTAssertFalse(waitUntil(timeout: 0.5) { loopbackPipe.isClosed }, "a loopback session is never closed")
        XCTAssertFalse(vncPipe.isClosed, "a VNC session is never closed")
    }
}
