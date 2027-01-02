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
// ABOUTME: Serve's public mode as `serve --public-url` assembles it, on an ephemeral port with a throwaway CA: the case the
// ABOUTME: end-to-end OAuth tests share. It starts the listeners and holds the requests a client, a browser and the owner make.

import XCTest
import HelperLib
@testable import mirroir_mcp

/// Everything here is the production path except the port, the state
/// directory and the CA, which a test cannot take from the owner's Mac. No
/// tool reaches a phone: `tools/list` and the viewer's handshake are enough
/// to prove a request got through each gate. The class holds no test: its
/// subclasses do.
class ServeOAuthEndToEndCase: XCTestCase {

    var certificates: TLSTestCertificates!
    var directory = ""
    var loop: SerialJobLoop!
    var publicServe: PublicServe?
    var viewerHub: ViewerHub!
    var sharing: SharingEngine!
    var loopback: NetworkHTTPServer?
    var session: URLSession!
    var origin = ""
    var port: UInt16 = 0
    let serveToken = ServeToken.generate()

    static let redirectURI = "https://app.example.com/callback"
    static let clientID = "https://app.example.com/client.json"
    static let verifier = String(repeating: "pkce-v3rifier-", count: 4)

    override func setUpWithError() throws {
        certificates = try TLSTestCertificates()
        try certificates.makeChain()
        // Short, so the approval socket in it fits a Unix socket's path.
        directory = try ApprovalSocketDirectory.make()

        port = try Self.freePort()
        origin = "https://localhost:\(port)"
        let options = PublicServe.Options(publicURL: try PublicURL(origin), port: port,
                                          certificatePath: certificates.path("fullchain.pem"),
                                          keyPath: certificates.path("leaf.key"))
        let prepared = try PublicServe.prepare(options, oauthDirectory: directory,
                                               sharingDirectory: directory + "/s", viewer: true)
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
        sharing = prepared.sharing
        publicServe = try PublicServe.start(
            prepared, allowedOrigins: [],
            mcpReply: { ServeCommand.mcpReply(for: server, endpoint: $0, on: jobs) },
            viewerHub: hub, guestHub: hub, onFailure: { _ in })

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
    static func freePort() throws -> UInt16 {
        let probe = try ListenerMode.loopback(port: 0).start(queue: DispatchQueue(label: "free-port"),
                                                              newConnection: { $0.cancel() }, onFailure: { _ in })
        let port = try XCTUnwrap(probe.port?.rawValue)
        ListenerMode.stopAndWait(probe)
        return port
    }

    // MARK: - Requests

    func send(_ method: String, _ path: String, base: String? = nil, body: Data? = nil,
                      headers: [String: String] = [:]) async throws -> (HTTPURLResponse, Data) {
        var request = URLRequest(url: try XCTUnwrap(URL(string: (base ?? origin) + path)))
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = 10
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        let (data, response) = try await session.data(for: request)
        return (try XCTUnwrap(response as? HTTPURLResponse), data)
    }

    func form(_ path: String, _ fields: [String: String],
                      headers: [String: String] = [:]) async throws -> (HTTPURLResponse, [String: Any]) {
        var all = headers
        all["Content-Type"] = OAuthHTTP.formMediaType
        let (response, data) = try await send("POST", path, body: Data(OAuthTestServer.form(fields).utf8), headers: all)
        return (response, (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:])
    }

    /// `tools/list` on `/mcp` with `token`, on the public listener or at `base`.
    func listTools(_ token: String?, base: String? = nil) async throws -> (HTTPURLResponse, Data) {
        var headers = ["Content-Type": "application/json"]
        headers["Authorization"] = token.map { "Bearer \($0)" }
        return try await send("POST", MCPHTTPEndpoint.path, base: base,
                              body: Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8), headers: headers)
    }

    var authorizeFields: [String: String] {
        ["client_id": Self.clientID, "redirect_uri": Self.redirectURI, "response_type": "code",
         "scope": "mcp offline_access", "state": "st4te", "code_challenge": PKCE.challenge(for: Self.verifier),
         "code_challenge_method": "S256", "resource": origin + MCPHTTPEndpoint.path]
    }

    /// The whole approval as its two ends carry it: `mirroir-mcp auth approve`
    /// waits on the real socket, a browser asks over the real HTTPS listener
    /// and is sent to the request's page, the owner reads the request's code
    /// in the list the socket carries and types it on that page, and the
    /// page's next load is the answer returned here. A request that fails a
    /// check is never stored: its own answer is returned.
    func approve(_ fields: [String: String]) async throws -> (HTTPURLResponse, Data) {
        let owner = try ApprovalSocketOwner(path: ApprovalSocket.path(in: directory))
        defer { owner.close() }
        let (asked, body) = try await send("GET", OAuthMetadata.authorizePath + "?" + OAuthTestServer.form(fields))
        guard asked.statusCode == 303, let pending = asked.value(forHTTPHeaderField: "Location"),
              pending.hasPrefix(OAuthMetadata.approvalPath + "?") else { return (asked, body) }
        let (page, html) = try await send("GET", pending)
        XCTAssertEqual(page.statusCode, 200)
        XCTAssertTrue(ApprovalPageText.asksForACode(String(decoding: html, as: UTF8.self)))
        let code = try XCTUnwrap(try owner.nextList().last?.code)
        let (sent, continuing) = try await send(
            "POST", pending, body: Data(OAuthTestServer.form([OAuthPages.codeField: code]).utf8),
            headers: ["Content-Type": OAuthHTTP.formMediaType, "Origin": origin])
        XCTAssertEqual(sent.statusCode, 200)
        XCTAssertTrue(ApprovalPageText.continues(String(decoding: continuing, as: UTF8.self)))
        guard case .approved = try owner.end() else {
            XCTFail("the terminal was not told of the approval")
            return (sent, continuing)
        }
        return try await send("GET", pending)
    }

    /// The raw upgrade request for `/rfb` with `token` in the subprotocol.
    func upgrade(origin: String, token: String) throws -> String {
        let client = try TLSTestClient(port: port)
        defer { client.close() }
        client.send("GET /rfb HTTP/1.1\r\nHost: localhost:\(port)\r\nOrigin: \(origin)\r\nUpgrade: websocket\r\n"
            + "Connection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
            + "Sec-WebSocket-Protocol: \(ViewerUpgradeCheck.protocolName), \(ViewerUpgradeCheck.tokenPrefix)\(token)\r\n\r\n")
        return client.readSome()
    }

    /// A viewer token as the viewer page gets one: its built-in client, the
    /// owner's approval on the Mac, and the code sent back to the page.
    func viewerToken() async throws -> String {
        let page = origin + PublicListenerRouter.viewerPrefix + "/"
        let request = ["client_id": OAuthClient.viewerClientID, "redirect_uri": page, "response_type": "code",
                       "scope": "viewer", "state": "v1ew", "code_challenge": PKCE.challenge(for: Self.verifier),
                       "code_challenge_method": "S256", "resource": origin + ViewerUpgradeCheck.socketPath]
        let (redirect, _) = try await approve(request)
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
}
