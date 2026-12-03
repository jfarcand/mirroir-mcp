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
// ABOUTME: A remote target with OAuth client credentials against an HTTPS stub serve: configuration rules, discovery
// ABOUTME: through both metadata documents, the Basic token request, the token cache, and one retry on a 401.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class RemoteClientCredentialsTests: XCTestCase {

    private static let clientID = "mirroir-machine-1"
    private static let secret = "s3cret/with+form:chars"
    private static let environment = ["XR_ID": clientID, "XR_SECRET": secret]
    private static let listReply = Data(#"{"jsonrpc":"2.0","id":1,"result":{"tools":[{"name":"tap"}]}}"#.utf8)

    /// What the stub serve answers, and what it saw; changed by the test while it runs.
    private final class Serve: @unchecked Sendable {
        private let lock = NSLock()
        private var issued = 0
        private var mcpRefusals = 0
        var origin = ""
        var expiresIn = 3_600
        var resourceOverride: String?
        var issuerOverride: String?
        var grants = ["authorization_code", "refresh_token", "client_credentials"]
        var refuseClient = false

        /// Refuse the next `count` calls to /mcp with 401.
        func refuseCalls(_ count: Int) { lock.withLock { mcpRefusals = count } }
        var tokensIssued: Int { lock.withLock { issued } }

        func answer(_ request: HTTPRequest) -> HTTPResponse {
            switch (request.method, request.path) {
            case ("GET", "/.well-known/oauth-protected-resource/mcp"):
                return json(["resource": resourceOverride ?? origin + "/mcp", "authorization_servers": [origin]])
            case ("GET", "/.well-known/oauth-authorization-server"):
                return json(["issuer": issuerOverride ?? origin, "token_endpoint": origin + "/oauth/token",
                             "grant_types_supported": grants])
            case ("POST", "/oauth/token"):
                let expected = RemoteClientCredentials.basicAuthorization(clientID: clientID, secret: secret)
                let form = String(decoding: request.body, as: UTF8.self)
                guard !refuseClient, request.headers["authorization"] == expected,
                      form.contains("grant_type=client_credentials"),
                      form.contains("resource=" + Self.formEncoded(origin + "/mcp")) else {
                    return HTTPResponse(status: 401, headers: ["Content-Type": "application/json"],
                                        body: Data(#"{"error":"invalid_client"}"#.utf8))
                }
                let token: Int = lock.withLock { issued += 1; return issued }
                return json(["access_token": "at-\(token)", "token_type": "Bearer", "expires_in": expiresIn])
            case ("POST", "/mcp"):
                let refused: Bool = lock.withLock {
                    guard mcpRefusals > 0 else { return false }
                    mcpRefusals -= 1
                    return true
                }
                guard !refused, request.headers["authorization"] == "Bearer at-\(tokensIssued)" else {
                    return HTTPResponse(status: 401, body: Data("expired".utf8))
                }
                return .json(200, RemoteClientCredentialsTests.listReply)
            default:
                return .text(404, "no")
            }
        }

        private static func formEncoded(_ text: String) -> String {
            text.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~")))
                ?? text
        }

        private func json(_ object: [String: Any]) -> HTTPResponse {
            .json(200, (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
        }
    }

    private var stub: HTTPSTestStub!
    private var serve: Serve!
    private var transport: URLSessionRemoteTransport!

    override func setUpWithError() throws {
        let serve = Serve()
        stub = try HTTPSTestStub { serve.answer($0) }
        serve.origin = stub.origin
        self.serve = serve
        transport = URLSessionRemoteTransport(session: URLSession(
            configuration: .ephemeral, delegate: AnchoredSessionDelegate(anchor: stub.anchor), delegateQueue: nil))
    }

    override func tearDown() {
        stub?.stop()
        stub = nil
    }

    private func config(url: String, token: String? = nil, id: String? = "XR_ID",
                        secret: String? = "XR_SECRET") -> TargetConfig {
        TargetConfig(type: RemoteTarget.configTypeName, bundleID: nil, processName: nil, windowTitleContains: nil,
                     url: url, tokenEnv: token, clientIDEnv: id, clientSecretEnv: secret)
    }

    private func target() throws -> RemoteTarget {
        try RemoteTarget.make(config: config(url: stub.origin + "/mcp"), name: "xr").get()
    }

    private func list(_ target: RemoteTarget) -> Result<[String: JSONValue], RemoteTargetError> {
        target.request(method: "tools/list", environment: Self.environment, transport: transport)
    }

    private func paths() -> [String] { stub.requests.map { "\($0.method) \($0.path)" } }

    // MARK: - Configuration

    func testTheConfigurationRules() throws {
        let https = "https://phone.example.com/mcp"
        XCTAssertEqual(try RemoteTarget.make(config: config(url: https), name: "a").get().credential,
                       .clientCredentials(idEnv: "XR_ID", secretEnv: "XR_SECRET"))
        let refusals: [(TargetConfig, String)] = [
            (config(url: "http://127.0.0.1:7457/mcp"), "its url must be https"),
            (config(url: https, secret: nil), "needs both"),
            (config(url: https, id: " "), "needs both"),
            (config(url: https, token: "XR_TOKEN"), "names both"),
            (config(url: https, token: "XR_TOKEN", id: nil), "names both"),
        ]
        for (config, expected) in refusals {
            guard case .failure(let error) = RemoteTarget.make(config: config, name: "xr") else {
                return XCTFail("accepted: \(config)")
            }
            XCTAssertTrue(error.message.contains(expected), error.message)
        }
        let json = #"{"targets": {"xr": {"type": "mirroir-remote", "url": "\#(https)", "client_id_env": "A", "client_secret_env": "B"}}}"#
        let decoded = try JSONDecoder().decode(TargetsFile.self, from: Data(json.utf8)).targets["xr"]
        XCTAssertEqual(decoded?.clientIDEnv, "A")
        XCTAssertEqual(decoded?.clientSecretEnv, "B")
    }

    func testMissingCredentialsSendNothing() throws {
        guard case .failure(let error) = try target().request(method: "tools/list", environment: ["XR_ID": "x"],
                                                              transport: transport) else {
            return XCTFail("a missing secret was not noticed")
        }
        XCTAssertTrue(error.message.contains("XR_SECRET not set"), error.message)
        XCTAssertTrue(stub.requests.isEmpty)
    }

    // MARK: - The flow

    func testDiscoveryThenATokenThenTheCall() throws {
        let result = try list(try target()).get()
        guard case .array(let tools)? = result["tools"] else { return XCTFail("\(result)") }
        XCTAssertEqual(tools.count, 1)
        XCTAssertEqual(paths(), ["GET /.well-known/oauth-protected-resource/mcp",
                                 "GET /.well-known/oauth-authorization-server", "POST /oauth/token", "POST /mcp"])
        XCTAssertNil(stub.requests.last?.headers["authorization"]?.range(of: Self.secret), "the secret stays at the AS")
    }

    func testTheTokenIsReusedUntilShortlyBeforeItExpires() throws {
        let target = try target()
        _ = try list(target).get()
        _ = try list(target).get()
        XCTAssertEqual(serve.tokensIssued, 1, "a token with an hour left is reused")

        serve.expiresIn = 30
        target.tokens.discard("at-1")
        _ = try list(target).get()
        _ = try list(target).get()
        XCTAssertEqual(serve.tokensIssued, 3, "a token inside the refresh margin is replaced at each call")
    }

    func testARefusedTokenIsReplacedOnceAndTheCallSentAgain() throws {
        let target = try target()
        _ = try list(target).get()
        serve.refuseCalls(1)
        XCTAssertNoThrow(try list(target).get())
        XCTAssertEqual(serve.tokensIssued, 2)

        serve.refuseCalls(5)
        guard case .failure(let error) = list(target) else { return XCTFail("a refused call succeeded") }
        XCTAssertTrue(error.message.contains("refused the token"), error.message)
        XCTAssertEqual(serve.tokensIssued, 3, "one new token, one retry, no loop")
    }

    func testAStaticTokenIsNeverRetried() throws {
        let target = try RemoteTarget.make(config: config(url: stub.origin + "/mcp", token: "XR_TOKEN", id: nil,
                                                          secret: nil), name: "xr").get()
        guard case .failure = target.request(method: "tools/list", environment: ["XR_TOKEN": "t"],
                                             transport: transport) else { return XCTFail("accepted") }
        XCTAssertEqual(paths(), ["POST /mcp"])
    }

    func testDiscoveryRefusals() throws {
        let cases: [(String, (Serve) -> Void)] = [
            ("another resource", { $0.resourceOverride = "https://elsewhere.example/mcp" }),
            ("is not the issuer", { $0.issuerOverride = "https://elsewhere.example" }),
            ("does not offer client_credentials", { $0.grants = ["authorization_code"] }),
            ("refused the client credentials: invalid_client", { $0.refuseClient = true }),
        ]
        for (expected, change) in cases {
            serve.resourceOverride = nil
            serve.issuerOverride = nil
            serve.grants = ["client_credentials"]
            serve.refuseClient = false
            change(serve)
            guard case .failure(let error) = list(try target()) else { return XCTFail("accepted: \(expected)") }
            XCTAssertTrue(error.message.contains(expected), error.message)
        }
        XCTAssertFalse(paths().contains("POST /mcp"), "nothing is called without a token")
    }

    func testTheMetadataURLsFollowTheRFCs() {
        XCTAssertEqual(RemoteClientCredentials.authorizationServerMetadataURL("https://a.example")?.absoluteString,
                       "https://a.example/.well-known/oauth-authorization-server")
        XCTAssertEqual(RemoteClientCredentials.authorizationServerMetadataURL("https://a.example:8443/t1/")?
            .absoluteString, "https://a.example:8443/.well-known/oauth-authorization-server/t1")
        XCTAssertNil(RemoteClientCredentials.authorizationServerMetadataURL("http://a.example"))
        XCTAssertEqual(OAuthClientAuthentication.basicCredentials(
            RemoteClientCredentials.basicAuthorization(clientID: "a:b", secret: Self.secret)).map { [$0.0, $0.1] },
                       ["a:b", Self.secret], "what the client sends is what the server reads")
    }

    func testTheTransportNeverFollowsARedirect() throws {
        let redirecting = try HTTPSTestStub { request in
            request.path == "/token"
                ? HTTPResponse(status: 307, headers: ["Location": "/elsewhere"])
                : .json(200, Data("{}".utf8))
        }
        defer { redirecting.stop() }
        // The session would follow; the transport's own task delegate must not.
        let anchored = URLSessionRemoteTransport(session: URLSession(
            configuration: .ephemeral, delegate: AnchoredSessionDelegate(anchor: redirecting.anchor,
                                                                       followsRedirects: true),
            delegateQueue: nil))
        let request = RemoteRequest(url: try XCTUnwrap(URL(string: redirecting.origin + "/token")),
                                    headers: ["Authorization": "Basic c2VjcmV0"], body: Data("a=b".utf8))
        let reply = try anchored.send(request, timeoutSeconds: 10).get()
        XCTAssertEqual(reply.status, 307, "the redirect itself is the reply")
        XCTAssertEqual(redirecting.requests.map(\.path), ["/token"], "the secret never went to the new location")
    }
}
