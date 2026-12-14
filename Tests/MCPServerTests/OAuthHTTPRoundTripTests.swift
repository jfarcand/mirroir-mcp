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
// ABOUTME: End-to-end OAuth over a real HTTP listener (plain loopback, no TLS): discovery, the code flow, refresh,
// ABOUTME: replay, revocation and the client-credentials flow, each followed by a request to the gated /mcp route.

import XCTest
@testable import mirroir_mcp

/// Answers every redirect with the redirect itself, so the test reads `Location`.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

final class OAuthHTTPRoundTripTests: XCTestCase {

    private var fixture: OAuthTestServer!
    private var listener: NetworkHTTPServer?
    private var base = ""
    private let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    override func setUpWithError() throws {
        fixture = try OAuthTestServer()
        let authorization = fixture.server
        let config = MCPHTTPEndpoint.Config(gate: try XCTUnwrap(authorization.gate(for: fixture.mcp)),
                                            allowedOrigins: [])
        let server = NetworkHTTPServer(mode: .loopback(port: 0)) { _ in }
        try server.start(responder: HTTPResponder(
            refuse: { request, _ in
                authorization.owns(path: request.path) ? nil : MCPHTTPEndpoint.refusalBeforeBody(request, config: config, report: .ignored)
            },
            respond: { request, _ in
                guard authorization.owns(path: request.path) else {
                    return .whole(.json(200, Data("{\"reached\":\"mcp\"}".utf8)))
                }
                return .whole(authorization.respond(to: request, peer: PeerAddress(host: "127.0.0.1")))
            },
            lane: { authorization.owns(path: $0.path) ? .authorization : .device }))
        listener = server
        base = "http://127.0.0.1:\(try XCTUnwrap(server.boundPort))"
    }

    override func tearDown() {
        listener?.stop()
        listener = nil
        fixture = nil
    }

    private func send(_ method: String, _ path: String, form: [String: String]? = nil,
                      headers: [String: String] = [:]) async throws -> (HTTPURLResponse, Data) {
        var request = URLRequest(url: try XCTUnwrap(URL(string: base + path)))
        request.httpMethod = method
        if let form {
            request.httpBody = Data(OAuthTestServer.form(form).utf8)
            request.setValue(OAuthHTTP.formMediaType, forHTTPHeaderField: "Content-Type")
        }
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        request.timeoutInterval = 10
        let (data, response) = try await session.data(for: request)
        return (try XCTUnwrap(response as? HTTPURLResponse), data)
    }

    private func callMCP(_ token: String?) async throws -> HTTPURLResponse {
        var headers = ["Content-Type": "application/json"]
        headers["Authorization"] = token.map { "Bearer \($0)" }
        var request = URLRequest(url: try XCTUnwrap(URL(string: base + "/mcp")))
        request.httpMethod = "POST"
        request.httpBody = Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}".utf8)
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        let (_, response) = try await session.data(for: request)
        return try XCTUnwrap(response as? HTTPURLResponse)
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testTheCodeFlowFromDiscoveryToRevocation() async throws {
        let challenge = try await callMCP(nil)
        XCTAssertEqual(challenge.statusCode, 401)
        let header = try XCTUnwrap(challenge.value(forHTTPHeaderField: "WWW-Authenticate"))
        XCTAssertTrue(header.contains("resource_metadata=\"https://phone.example.com/.well-known/oauth-protected-resource/mcp\""))

        let (_, prm) = try await send("GET", "/.well-known/oauth-protected-resource/mcp")
        XCTAssertEqual(try object(prm)["authorization_servers"] as? [String], [OAuthTestServer.issuer])
        let (_, asm) = try await send("GET", OAuthMetadata.authorizationServerPath)
        XCTAssertEqual(try object(asm)["issuer"] as? String, OAuthTestServer.issuer)

        let query = OAuthTestServer.form(OAuthTestServer.authorizeParameters())
        let (page, _) = try await send("GET", OAuthMetadata.authorizePath + "?" + query)
        XCTAssertEqual(page.statusCode, 200, "with nobody waiting on the Mac the request is shown and not stored")

        let owner = fixture.approvals.desk.owner
        guard case .waiting(let waiter) = owner.enter() else { return XCTFail("the desk was busy") }
        let (asked, _) = try await send("GET", OAuthMetadata.authorizePath + "?" + query)
        XCTAssertEqual(asked.statusCode, 303)
        let pending = try XCTUnwrap(asked.value(forHTTPHeaderField: "Location"))
        XCTAssertTrue(pending.hasPrefix(OAuthMetadata.approvalPath + "?"), pending)
        // This listener is plain HTTP, where no client keeps a Secure cookie: the test carries it by hand.
        let cookie = ["Cookie": String(try XCTUnwrap(asked.value(forHTTPHeaderField: "Set-Cookie")).prefix { $0 != ";" })]
        let (bare, _) = try await send("GET", pending)
        XCTAssertEqual(bare.statusCode, 404, "the address of the page is not enough")
        let (shown, html) = try await send("GET", pending, headers: cookie)
        XCTAssertEqual(shown.statusCode, 200)
        XCTAssertTrue(ApprovalPageText.asksForACode(String(decoding: html, as: UTF8.self)))
        let macCode = try XCTUnwrap(owner.pending().first?.code, "the Mac lists the request with its code")
        var posted = cookie
        posted["Origin"] = OAuthTestServer.issuer
        let (sent, continuing) = try await send("POST", pending, form: [OAuthPages.codeField: macCode], headers: posted)
        XCTAssertEqual(sent.statusCode, 200)
        XCTAssertTrue(ApprovalPageText.continues(String(decoding: continuing, as: UTF8.self)))
        XCTAssertEqual(owner.refuseAll(as: waiter), .timeLimit, "the code from the page ended the owner's wait")
        let (redirect, _) = try await send("GET", pending, headers: cookie)
        XCTAssertEqual(redirect.statusCode, 303)
        let location = try XCTUnwrap(redirect.value(forHTTPHeaderField: "Location"))
        let returned = try URLFormCodec.decode(try XCTUnwrap(URLComponents(string: location)?.percentEncodedQuery))
        XCTAssertEqual(returned["iss"], OAuthTestServer.issuer)
        let code = try XCTUnwrap(returned["code"])

        let (exchanged, tokens) = try await send("POST", OAuthMetadata.tokenPath, form: [
            "grant_type": "authorization_code", "code": code, "redirect_uri": OAuthTestServer.redirectURI,
            "client_id": OAuthTestServer.publicClientID, "code_verifier": OAuthTestServer.verifier])
        XCTAssertEqual(exchanged.statusCode, 200)
        XCTAssertEqual(exchanged.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        let access = try XCTUnwrap(try object(tokens)["access_token"] as? String)
        let refresh = try XCTUnwrap(try object(tokens)["refresh_token"] as? String)
        let admitted = try await callMCP(access)
        XCTAssertEqual(admitted.statusCode, 200)

        let refreshForm = ["grant_type": "refresh_token", "refresh_token": refresh,
                           "client_id": OAuthTestServer.publicClientID]
        let (_, rotated) = try await send("POST", OAuthMetadata.tokenPath, form: refreshForm)
        let renewed = try XCTUnwrap(try object(rotated)["access_token"] as? String)
        let renewedCall = try await callMCP(renewed)
        XCTAssertEqual(renewedCall.statusCode, 200)

        let (replayed, _) = try await send("POST", OAuthMetadata.tokenPath, form: refreshForm)
        XCTAssertEqual(replayed.statusCode, 400)
        let afterReplay = try await callMCP(renewed)
        XCTAssertEqual(afterReplay.statusCode, 401, "the replay revoked the family")
    }

    func testAMachineClientGetsATokenAndLosesItOnRevocation() async throws {
        let machine = try fixture.addMachineClient()
        let basic = OAuthTestServer.basic(machine.id, machine.secret)
        let (issued, body) = try await send("POST", OAuthMetadata.tokenPath, form: [
            "grant_type": "client_credentials", "resource": OAuthTestServer.issuer + "/mcp", "scope": "mcp",
        ], headers: ["Authorization": basic])
        XCTAssertEqual(issued.statusCode, 200)
        let access = try XCTUnwrap(try object(body)["access_token"] as? String)
        XCTAssertNil(try object(body)["refresh_token"])
        let admitted = try await callMCP(access)
        XCTAssertEqual(admitted.statusCode, 200)

        let (revoked, _) = try await send("POST", OAuthMetadata.revokePath, form: ["token": access],
                                          headers: ["Authorization": basic])
        XCTAssertEqual(revoked.statusCode, 200)
        let refused = try await callMCP(access)
        XCTAssertEqual(refused.statusCode, 401)
        XCTAssertTrue(refused.value(forHTTPHeaderField: "WWW-Authenticate")?.contains("error=\"invalid_token\"") ?? false)
    }

    func testAStaticServeTokenIsNotAnAccessToken() async throws {
        let refused = try await callMCP(ServeToken.generate())
        XCTAssertEqual(refused.statusCode, 401)
    }
}
