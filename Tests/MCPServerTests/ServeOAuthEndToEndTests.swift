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
// ABOUTME: Starts serve's public mode as `serve --public-url` assembles it, on an ephemeral port with a throwaway CA, and
// ABOUTME: drives OAuth end to end over HTTPS: code+PKCE, /mcp, refresh, revoke, client credentials, DCR, CIMD, viewer.

import XCTest
import HelperLib
@testable import mirroir_mcp

/// Everything here is the production path except the port, the state
/// directory and the CA, which a test cannot take from the owner's Mac. No
/// tool reaches a phone: `tools/list` and the viewer's handshake are enough
/// to prove a request got through each gate.
final class ServeOAuthEndToEndTests: XCTestCase {

    private var certificates: TLSTestCertificates!
    private var directory = ""
    private var ownerKey = ""
    private var loop: SerialJobLoop!
    private var publicServe: PublicServe?
    private var viewerHub: ViewerHub!
    private var loopback: NetworkHTTPServer?
    private var session: URLSession!
    private var origin = ""
    private var port: UInt16 = 0
    private let serveToken = ServeToken.generate()

    private static let redirectURI = "https://app.example.com/callback"
    private static let clientID = "https://app.example.com/client.json"
    private static let verifier = String(repeating: "pkce-v3rifier-", count: 4)

    override func setUpWithError() throws {
        certificates = try TLSTestCertificates()
        try certificates.makeChain()
        directory = NSTemporaryDirectory() + "serve-oauth-" + UUID().uuidString
        ownerKey = OwnerKey.generate()
        try OwnerKey.store(ownerKey, in: directory)

        port = try Self.freePort()
        origin = "https://localhost:\(port)"
        let options = PublicServe.Options(publicURL: try PublicURL(origin), port: port,
                                          certificatePath: certificates.path("fullchain.pem"),
                                          keyPath: certificates.path("leaf.key"))
        let prepared = try PublicServe.prepare(options, oauthDirectory: directory, viewer: true)
        try prepared.authorization.context.clients.add(OAuthClient(
            clientID: Self.clientID, name: "Example App", registration: .dynamic, authMethod: .none, secretHash: nil,
            grantTypes: [.authorizationCode, .refreshToken], redirectURIs: [Self.redirectURI], createdAt: Date()))

        let server = MCPServer(policy: PermissionPolicy(skipPermissions: false, config: nil), transport: .http,
                               extensions: [OAuthMetadata.clientCredentialsExtension])
        let jobs = SerialJobLoop()
        loop = jobs
        Thread { jobs.runUntilClosed() }.start()
        let hub = ViewerFixtures.hub(stream: FedFrameStream(), caller: RecordingToolCaller())
        viewerHub = hub
        publicServe = try PublicServe.start(
            prepared, allowedOrigins: [],
            mcpReply: { ServeCommand.mcpReply(for: server, endpoint: $0, on: jobs) },
            viewerHub: hub, onFailure: { _ in })

        // The loopback listener serve runs beside it, with the static token.
        let listener = NetworkHTTPServer(mode: .loopback(port: 0)) { _ in }
        try listener.start(responder: ServeCommand.responder(
            for: server, endpoint: MCPHTTPEndpoint.Config(gate: AccessGate(credential: .serveToken(serveToken)),
                                                          allowedOrigins: []), on: jobs))
        loopback = listener

        let root = try XCTUnwrap(TLSIdentityLoader.parseCertificates(certificates.text("root.pem")).first)
        session = URLSession(configuration: .ephemeral, delegate: AnchoredSessionDelegate(anchor: root),
                             delegateQueue: nil)
    }

    override func tearDown() {
        session?.invalidateAndCancel()
        publicServe?.stop()
        loopback?.stop()
        loop?.close()
        certificates?.remove()
        try? FileManager.default.removeItem(atPath: directory)
    }

    /// A port nothing listens on: bound once by the system's choice, then released.
    private static func freePort() throws -> UInt16 {
        let probe = try ListenerMode.loopback(port: 0).start(queue: DispatchQueue(label: "free-port"),
                                                              newConnection: { $0.cancel() }, onFailure: { _ in })
        let port = try XCTUnwrap(probe.port?.rawValue)
        ListenerMode.stopAndWait(probe)
        return port
    }

    // MARK: - Requests

    private func send(_ method: String, _ path: String, base: String? = nil, body: Data? = nil,
                      headers: [String: String] = [:]) async throws -> (HTTPURLResponse, Data) {
        var request = URLRequest(url: try XCTUnwrap(URL(string: (base ?? origin) + path)))
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = 10
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        let (data, response) = try await session.data(for: request)
        return (try XCTUnwrap(response as? HTTPURLResponse), data)
    }

    private func form(_ path: String, _ fields: [String: String],
                      headers: [String: String] = [:]) async throws -> (HTTPURLResponse, [String: Any]) {
        var all = headers
        all["Content-Type"] = OAuthHTTP.formMediaType
        let (response, data) = try await send("POST", path, body: Data(OAuthTestServer.form(fields).utf8), headers: all)
        return (response, (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:])
    }

    /// `tools/list` on `/mcp` with `token`, on the public listener or at `base`.
    private func listTools(_ token: String?, base: String? = nil) async throws -> (HTTPURLResponse, Data) {
        var headers = ["Content-Type": "application/json"]
        headers["Authorization"] = token.map { "Bearer \($0)" }
        return try await send("POST", MCPHTTPEndpoint.path, base: base,
                              body: Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8), headers: headers)
    }

    private var authorizeFields: [String: String] {
        ["client_id": Self.clientID, "redirect_uri": Self.redirectURI, "response_type": "code",
         "scope": "mcp offline_access", "state": "st4te", "code_challenge": PKCE.challenge(for: Self.verifier),
         "code_challenge_method": "S256", "resource": origin + MCPHTTPEndpoint.path]
    }

    // MARK: - Flows

    func testTheCodeFlowWithTheOwnerKeyThenRefreshAndRevoke() async throws {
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
        XCTAssertEqual(page.statusCode, 200)
        var approval = authorizeFields
        approval[OwnerKeyAuthenticator.fieldName] = ownerKey
        approval[OAuthPages.actionField] = OAuthPages.approveAction
        let (redirect, _) = try await form(OAuthMetadata.authorizePath, approval, headers: ["Origin": origin])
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

    /// The raw upgrade request for `/rfb` with `token` in the subprotocol.
    private func upgrade(origin: String, token: String) throws -> String {
        let client = try TLSTestClient(port: port)
        defer { client.close() }
        client.send("GET /rfb HTTP/1.1\r\nHost: localhost:\(port)\r\nOrigin: \(origin)\r\nUpgrade: websocket\r\n"
            + "Connection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
            + "Sec-WebSocket-Protocol: \(ViewerUpgradeCheck.protocolName), \(ViewerUpgradeCheck.tokenPrefix)\(token)\r\n\r\n")
        return client.readSome()
    }

    /// A viewer token as the viewer page gets one: its built-in client, the
    /// owner key, and the code sent back to the page.
    private func viewerToken() async throws -> String {
        let page = origin + PublicListenerRouter.viewerPrefix + "/"
        var request = ["client_id": OAuthClient.viewerClientID, "redirect_uri": page, "response_type": "code",
                       "scope": "viewer", "state": "v1ew", "code_challenge": PKCE.challenge(for: Self.verifier),
                       "code_challenge_method": "S256", "resource": origin + ViewerUpgradeCheck.socketPath]
        request[OwnerKeyAuthenticator.fieldName] = ownerKey
        request[OAuthPages.actionField] = OAuthPages.approveAction
        let (redirect, _) = try await form(OAuthMetadata.authorizePath, request, headers: ["Origin": origin])
        let location = try XCTUnwrap(redirect.value(forHTTPHeaderField: "Location"))
        XCTAssertTrue(location.hasPrefix(page + "?"), location)
        let returned = try URLFormCodec.decode(try XCTUnwrap(URLComponents(string: location)?.percentEncodedQuery))
        let (exchanged, tokens) = try await form(OAuthMetadata.tokenPath, [
            "grant_type": "authorization_code", "code": try XCTUnwrap(returned["code"]), "redirect_uri": page,
            "client_id": OAuthClient.viewerClientID, "code_verifier": Self.verifier,
        ], headers: ["Origin": origin])
        XCTAssertEqual(exchanged.value(forHTTPHeaderField: "Access-Control-Allow-Origin"), origin)
        return try XCTUnwrap(tokens["access_token"] as? String)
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
        approval[OwnerKeyAuthenticator.fieldName] = ownerKey
        approval[OAuthPages.actionField] = OAuthPages.approveAction
        let (redirect, _) = try await form(OAuthMetadata.authorizePath, approval, headers: ["Origin": origin])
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
        approval[OwnerKeyAuthenticator.fieldName] = ownerKey
        approval[OAuthPages.actionField] = OAuthPages.approveAction
        let (refused, body) = try await send("POST", OAuthMetadata.authorizePath,
                                             body: Data(OAuthTestServer.form(approval).utf8),
                                             headers: ["Content-Type": OAuthHTTP.formMediaType, "Origin": origin])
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

    func testThePublicModeCloserNeverClosesAServeTokenOrVNCSession() async throws {
        // A loopback /rfb session opened with the static serve token, with the authority the upgrade check gives it.
        let loopbackGate = AccessGate(credential: .serveToken(serveToken))
        let upgrade = HTTPRequest(method: "GET", path: ViewerUpgradeCheck.socketPath, headers: [
            "host": "localhost:8766", "origin": "http://localhost:8766", "upgrade": "websocket",
            "connection": "Upgrade", "sec-websocket-version": "13", "sec-websocket-key": "dGhlIHNhbXBsZSBub25jZQ==",
            "sec-websocket-protocol": "\(ViewerUpgradeCheck.protocolName), \(ViewerUpgradeCheck.tokenPrefix)\(serveToken)",
        ], body: Data())
        let config = ViewerEndpointConfig(port: 8766, gate: loopbackGate, allowedOrigins: [])
        guard case .upgrade(_, let authority) = ViewerUpgradeCheck.judge(upgrade, config: config) else {
            return XCTFail("the serve token does not open the loopback socket")
        }
        XCTAssertNil(authority, "a serve-token session has no OAuth authority")
        let loopbackPipe = InMemoryTransport()
        try RFBClientSession(hub: viewerHub, transport: loopbackPipe, auth: .preAuthenticatedToken, kind: "web",
                             throttle: nil, authority: authority).start()
        XCTAssertTrue(loopbackPipe.waitStarted())
        XCTAssertEqual(try loopbackPipe.read(12), Array("RFB 003.008\n".utf8), "attached, then greeted")

        // A native VNC session, authenticated so it is attached to the hub as the VNC listener's are.
        let vncPipe = InMemoryTransport()
        try RFBClientSession(hub: viewerHub, transport: vncPipe, auth: .vncPassword(ViewerFixtures.password),
                             kind: "vnc", throttle: AuthThrottle(baseDelay: 0.01, maxDelay: 0.02)).start()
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
        XCTAssertFalse(waitUntil(timeout: 0.5) { loopbackPipe.isClosed }, "a serve-token session is never closed")
        XCTAssertFalse(vncPipe.isClosed, "a VNC session is never closed")
    }
}
