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
// ABOUTME: Shared fixture for the OAuth server tests: a temporary state directory, a settable clock, clients and requests.
// ABOUTME: Drives the real LocalAuthorizationServer and stores; nothing here stands in for production code.

import Foundation
import XCTest
@testable import mirroir_mcp

/// A wall clock the tests move by hand.
final class OAuthTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_900_000_000)

    var now: Date { lock.withLock { current } }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { current += seconds }
    }

    /// The clock as the stores take it.
    var source: @Sendable () -> Date { { [self] in now } }

    /// The same clock as the stores' monotonic one: seconds since the start, advanced together.
    var uptime: @Sendable () -> TimeInterval { { [self] in now.timeIntervalSince1970 } }
}

/// Stands in for the outbound HTTPS fetch of a client metadata document (a
/// network boundary): answers what the test set, and counts every fetch, so
/// a test can prove that nothing was fetched before the owner approved.
final class StubMetadataFetcher: ClientMetadataFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var answer: ClientMetadataFetch = .unreachable("no answer set")
    private var urls: [URL] = []

    /// The URLs fetched so far.
    var fetched: [URL] { lock.withLock { urls } }

    func answer(_ outcome: ClientMetadataFetch) {
        lock.withLock { answer = outcome }
    }

    /// Answer every fetch with `document` serialized.
    func serve(_ document: [String: Any], maxAge: TimeInterval? = nil) throws {
        answer(.document(try JSONSerialization.data(withJSONObject: document), maxAge: maxAge))
    }

    func fetch(_ url: URL) -> ClientMetadataFetch {
        lock.withLock {
            urls.append(url)
            return answer
        }
    }
}

/// One authorization server over a fresh temporary directory, with its
/// approval desk, a public client registered for the code flow, and helpers
/// that build the requests a client sends and give the owner's answer.
final class OAuthTestServer {

    static let issuer = "https://phone.example.com"
    static let peer = PeerAddress(host: "203.0.113.7")
    static let redirectURI = "https://app.example.com/callback"
    static let loopbackRedirect = "http://127.0.0.1/callback"
    static let publicClientID = "https://app.example.com/client.json"
    static let verifier = String(repeating: "v3r1f13r-", count: 6)

    let directory: String
    let clock = OAuthTestClock()
    /// The desk the server's authorize endpoint opens requests on, with its owner side.
    let approvals = ApprovalDeskHarness()
    let server: LocalAuthorizationServer
    let mcp: ProtectedResource
    let rfb: ProtectedResource
    let metadata = StubMetadataFetcher()

    var context: OAuthServerContext { server.context }

    init(limiter: OAuthRateLimiter = OAuthRateLimiter(limits: [:])) throws {
        directory = NSTemporaryDirectory() + "oauth-" + UUID().uuidString
        mcp = ProtectedResource(identifier: try XCTUnwrap(ResourceIdentifier(Self.issuer + "/mcp")), scope: "mcp")
        rfb = ProtectedResource(identifier: try XCTUnwrap(ResourceIdentifier(Self.issuer + "/rfb")), scope: "viewer")
        server = try LocalAuthorizationServer(
            issuer: try XCTUnwrap(URL(string: Self.issuer)), resources: [mcp, rfb], directory: directory,
            approvals: approvals.desk.browser, metadataFetcher: metadata,
            limiter: limiter, now: clock.source, uptime: clock.uptime)
        try context.clients.add(Self.publicClient(redirects: [Self.redirectURI, Self.loopbackRedirect]))
    }

    deinit {
        try? FileManager.default.removeItem(atPath: directory)
    }

    /// A self-registered public client for the code flow.
    static func publicClient(id: String = publicClientID, redirects: [String]) -> OAuthClient {
        OAuthClient(clientID: id, name: "Example App", registration: .dynamic, authMethod: .none,
                    secretHash: nil, grantTypes: [.authorizationCode, .refreshToken], redirectURIs: redirects,
                    createdAt: Date(timeIntervalSince1970: 1_900_000_000))
    }

    /// Register an owner-made machine client; returns its id and secret.
    func addMachineClient(named name: String = "ci") throws -> (id: String, secret: String) {
        let made = OAuthClient.machine(named: name, now: clock.now)
        try context.clients.add(made.client)
        return (made.client.clientID, made.secret)
    }

    // MARK: - Requests

    /// Form-encode `fields` (every value percent-encoded).
    static func form(_ fields: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return fields.keys.sorted().map { name in
            "\(name)=\(fields[name]?.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }.joined(separator: "&")
    }

    /// The parameters of an authorization request the public client sends.
    static func authorizeParameters(_ overrides: [String: String?] = [:]) -> [String: String] {
        var fields: [String: String] = [
            "client_id": publicClientID, "redirect_uri": redirectURI, "response_type": "code",
            "scope": "mcp offline_access", "state": "st4te", "code_challenge": PKCE.challenge(for: verifier),
            "code_challenge_method": "S256", "resource": issuer + "/mcp",
        ]
        for (name, value) in overrides { fields[name] = value }
        return fields
    }

    /// GET `path` as the tests' browser, which sends its cookie unless `headers` holds another.
    func get(_ path: String, query: [String: String] = [:], headers: [String: String] = [:],
             peer: PeerAddress = OAuthTestServer.peer) -> HTTPResponse {
        let all = Self.browserCookie.merging(headers) { _, given in given }
        return server.respond(to: HTTPRequest(method: "GET", path: path, query: Self.form(query), headers: all,
                                              body: Data()), peer: peer)
    }

    /// GET the page a redirect to the pending page names.
    func follow(_ redirect: HTTPResponse) -> HTTPResponse {
        guard let handle = Self.handle(in: redirect) else { return redirect }
        return get(OAuthMetadata.approvalPath, query: [OAuthApprovalEndpoint.handleParameter: handle])
    }

    /// The `cookie` header of the one browser most tests are: it already holds the cookie a
    /// stored request is tied to, so the desk harness reads the same requests.
    static let browserCookie = ["cookie": "\(ApprovalCookie.name)=\(ApprovalDeskHarness.browser)"]

    /// The handle in a redirect to the pending page; nil for any other answer.
    static func handle(in response: HTTPResponse) -> String? {
        guard response.status == 303, let location = response.headers["Location"],
              let parts = URLComponents(string: location), parts.path == OAuthMetadata.approvalPath else { return nil }
        return parts.queryItems?.first { $0.name == OAuthApprovalEndpoint.handleParameter }?.value
    }

    func post(_ path: String, _ fields: [String: String], headers: [String: String] = [:],
              origin: String? = issuer) -> HTTPResponse {
        var all = ["content-type": OAuthHTTP.formMediaType]
        all["origin"] = origin
        all.merge(headers) { _, given in given }
        return server.respond(
            to: HTTPRequest(method: "POST", path: path, headers: all, body: Data(Self.form(fields).utf8)),
            peer: Self.peer)
    }

    /// The whole approval of one request: someone waits on the Mac, the
    /// browser asks, the owner types the code the Mac shows on the request's
    /// page, and the page's next load collects the answer. Returns that
    /// answer; or the authorize endpoint's own, when the request fails a
    /// check and is never stored.
    func approve(_ overrides: [String: String?] = [:], file: StaticString = #filePath, line: UInt = #line)
        -> HTTPResponse {
        ApprovalFlow.run(query: Self.authorizeParameters(overrides), desk: approvals, file: file, line: line) {
            server.respond(to: $0, peer: Self.peer)
        }
    }

    /// As `approve`, but the owner types `no`.
    func refuse(_ overrides: [String: String?] = [:], file: StaticString = #filePath, line: UInt = #line)
        -> HTTPResponse {
        ApprovalFlow.run(query: Self.authorizeParameters(overrides), desk: approvals, refusing: true,
                         file: file, line: line) { server.respond(to: $0, peer: Self.peer) }
    }

    /// The query parameters of a redirect's `Location`.
    static func redirectParameters(_ response: HTTPResponse) throws -> [String: String] {
        let location = try XCTUnwrap(response.headers["Location"])
        let query = try XCTUnwrap(URLComponents(string: location)?.percentEncodedQuery)
        return try URLFormCodec.decode(query)
    }

    /// Approve the default request and return its code.
    func code(_ overrides: [String: String?] = [:]) throws -> String {
        let response = approve(overrides)
        XCTAssertEqual(response.status, 303)
        return try XCTUnwrap(Self.redirectParameters(response)["code"])
    }

    /// Exchange `code` at the token endpoint.
    func exchange(_ code: String, _ overrides: [String: String?] = [:]) -> HTTPResponse {
        var fields = ["grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirectURI,
                      "client_id": Self.publicClientID, "code_verifier": Self.verifier]
        for (name, value) in overrides { fields[name] = value }
        return post(OAuthMetadata.tokenPath, fields, origin: nil)
    }

    /// A JSON body as a dictionary.
    static func json(_ response: HTTPResponse) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
    }

    /// The `error` of a JSON error body.
    static func error(_ response: HTTPResponse) throws -> String? {
        try json(response)["error"] as? String
    }

    /// `Basic` credentials for `id` and `secret`.
    static func basic(_ id: String, _ secret: String) -> String {
        "Basic " + Data("\(id):\(secret)".utf8).base64EncodedString()
    }
}
