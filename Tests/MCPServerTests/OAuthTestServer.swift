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

/// One authorization server over a fresh temporary directory, with an owner
/// key set, a public client registered for the code flow, and helpers that
/// build the requests a client sends.
final class OAuthTestServer {

    static let issuer = "https://phone.example.com"
    static let peer = PeerAddress(host: "203.0.113.7")
    static let redirectURI = "https://app.example.com/callback"
    static let loopbackRedirect = "http://127.0.0.1/callback"
    static let publicClientID = "https://app.example.com/client.json"
    static let verifier = String(repeating: "v3r1f13r-", count: 6)

    let directory: String
    let clock = OAuthTestClock()
    let ownerKey: String
    let server: LocalAuthorizationServer
    let mcp: ProtectedResource
    let rfb: ProtectedResource
    let metadata = StubMetadataFetcher()

    var context: OAuthServerContext { server.context }

    init(limiter: OAuthRateLimiter = OAuthRateLimiter(limits: [:]),
         throttle: @escaping @Sendable () -> AuthThrottle = { AuthThrottle(baseDelay: 0, maxDelay: 0, maxPending: 1) })
        throws {
        directory = NSTemporaryDirectory() + "oauth-" + UUID().uuidString
        ownerKey = OwnerKey.generate()
        try OwnerKey.store(ownerKey, in: directory)
        mcp = ProtectedResource(identifier: try XCTUnwrap(ResourceIdentifier(Self.issuer + "/mcp")), scope: "mcp")
        rfb = ProtectedResource(identifier: try XCTUnwrap(ResourceIdentifier(Self.issuer + "/rfb")), scope: "viewer")
        server = try LocalAuthorizationServer(
            issuer: try XCTUnwrap(URL(string: Self.issuer)), resources: [mcp, rfb], directory: directory,
            owner: OwnerKeyAuthenticator(directory: directory,
                                         throttles: PeerAuthThrottles(maxPeers: 16, make: throttle)), metadataFetcher: metadata,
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

    func get(_ path: String, query: [String: String] = [:]) -> HTTPResponse {
        server.respond(to: HTTPRequest(method: "GET", path: path, query: Self.form(query), headers: [:], body: Data()),
                       peer: Self.peer)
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

    /// The owner's POST to the authorize endpoint.
    func approve(_ overrides: [String: String?] = [:], key: String? = nil, action: String = "approve") -> HTTPResponse {
        var fields = Self.authorizeParameters(overrides)
        fields[OwnerKeyAuthenticator.fieldName] = key ?? ownerKey
        fields[OAuthPages.actionField] = action
        return post(OAuthMetadata.authorizePath, fields)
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
