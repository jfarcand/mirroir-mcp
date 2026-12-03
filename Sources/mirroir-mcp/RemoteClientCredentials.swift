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
// ABOUTME: Gets a remote target its access token with OAuth client credentials: discovers the authorization server
// ABOUTME: through the serve's protected-resource metadata, asks its token endpoint, and caches the token until near expiry.

import Foundation
import HelperLib

/// The access token a client-credentials remote target holds, and until when
/// it is used. One instance is shared by the copies of a target; `lock`
/// keeps two calls from asking for a token at once.
final class RemoteAccessTokens: @unchecked Sendable {
    // @unchecked Sendable: the mutable state is only touched under `lock`.

    /// A token and when to stop using it.
    struct Issued: Sendable, Equatable {
        let token: String
        let expiresAt: Date
    }

    private let lock = NSLock()
    private var held: Issued?
    private let now: @Sendable () -> Date

    init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    /// The held token while it has more than the refresh margin left;
    /// otherwise the one `issue` returns, which is then held.
    func current(issue: () -> Result<Issued, RemoteTargetError>) -> Result<String, RemoteTargetError> {
        lock.withLock {
            let margin = TimeInterval(TimingConstants.oauthRemoteTokenRefreshMarginSeconds)
            if let held, held.expiresAt.timeIntervalSince(now()) > margin { return .success(held.token) }
            switch issue() {
            case .failure(let error):
                held = nil
                return .failure(error)
            case .success(let issued):
                held = issued
                return .success(issued.token)
            }
        }
    }

    /// Stop using `token`, which the serve refused; a newer token is kept.
    func discard(_ token: String) {
        lock.withLock {
            if held?.token == token { held = nil }
        }
    }
}

/// The client-credentials flow of the MCP extension
/// `io.modelcontextprotocol/oauth-client-credentials`, as a client:
/// 1. the serve's protected-resource metadata (RFC 9728) names its
///    authorization server, and must be about the target's own URL;
/// 2. that server's metadata (RFC 8414) gives its token endpoint, which must
///    be https and offer `client_credentials`;
/// 3. the token endpoint trades the client's id and secret (HTTP Basic) for an
///    access token bound to the target's URL (RFC 8707).
enum RemoteClientCredentials {

    /// A new access token for `target`, or why there is none. Each refusal
    /// names the step and the URL that failed.
    static func issue(for target: RemoteTarget, clientID: String, secret: String,
                      transport: any RemoteTransport, now: Date = Date()) -> Result<RemoteAccessTokens.Issued, RemoteTargetError> {
        guard let resource = ResourceIdentifier(target.url.absoluteString),
              let metadataURL = OAuthMetadata.protectedResourceURL(for: resource) else {
            return .failure(.config("target '\(target.name)' uses client credentials, so its url must be https"))
        }
        let issuer: String
        switch protectedResource(at: metadataURL, resource: resource, target: target.name, transport: transport) {
        case .failure(let error): return .failure(error)
        case .success(let value): issuer = value
        }
        let tokenEndpoint: URL
        switch authorizationServer(issuer, target: target.name, transport: transport) {
        case .failure(let error): return .failure(error)
        case .success(let value): tokenEndpoint = value
        }
        return token(from: tokenEndpoint, clientID: clientID, secret: secret, resource: resource,
                     target: target.name, transport: transport, now: now)
    }

    // MARK: - Discovery

    /// The issuer the protected-resource metadata at `url` names.
    static func protectedResource(at url: URL, resource: ResourceIdentifier, target: String,
                                  transport: any RemoteTransport) -> Result<String, RemoteTargetError> {
        let document: [String: Any]
        switch json(at: url, target: target, what: "protected-resource metadata", transport: transport) {
        case .failure(let error): return .failure(error)
        case .success(let value): document = value
        }
        guard let named = document["resource"] as? String, ResourceIdentifier(named) == resource else {
            return .failure(.call("target '\(target)': the metadata at \(url.absoluteString) is about another "
                + "resource than \(resource.canonical)"))
        }
        guard let issuer = (document["authorization_servers"] as? [String])?.first else {
            return .failure(.call("target '\(target)': the metadata at \(url.absoluteString) names no "
                + "authorization server"))
        }
        return .success(issuer)
    }

    /// The token endpoint of `issuer`, read from its metadata.
    static func authorizationServer(_ issuer: String, target: String,
                                    transport: any RemoteTransport) -> Result<URL, RemoteTargetError> {
        guard let metadataURL = authorizationServerMetadataURL(issuer) else {
            return .failure(.call("target '\(target)': the authorization server \(issuer) is not an https URL"))
        }
        let document: [String: Any]
        switch json(at: metadataURL, target: target, what: "authorization-server metadata", transport: transport) {
        case .failure(let error): return .failure(error)
        case .success(let value): document = value
        }
        guard document["issuer"] as? String == issuer else {
            return .failure(.call("target '\(target)': the metadata at \(metadataURL.absoluteString) is not "
                + "the issuer \(issuer)'s"))
        }
        guard let text = document["token_endpoint"] as? String, let endpoint = URL(string: text),
              endpoint.scheme == ResourceIdentifier.scheme, endpoint.host != nil else {
            return .failure(.call("target '\(target)': \(issuer) has no https token endpoint"))
        }
        if let grants = document["grant_types_supported"] as? [String],
           !grants.contains(OAuthGrantType.clientCredentials.rawValue) {
            return .failure(.call("target '\(target)': \(issuer) does not offer client_credentials. "
                + "Start that serve with a build that has the client-credentials extension."))
        }
        return .success(endpoint)
    }

    /// RFC 8414 §3.1: the well-known path goes between the issuer's host and its path.
    static func authorizationServerMetadataURL(_ issuer: String) -> URL? {
        guard let components = URLComponents(string: issuer), components.scheme == ResourceIdentifier.scheme,
              let host = components.host, !host.isEmpty, components.query == nil, components.fragment == nil else {
            return nil
        }
        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        let port = components.port.map { ":\($0)" } ?? ""
        return URL(string: "https://\(host)\(port)\(OAuthMetadata.authorizationServerPath)\(path)")
    }

    private static func json(at url: URL, target: String, what: String,
                             transport: any RemoteTransport) -> Result<[String: Any], RemoteTargetError> {
        let request = RemoteRequest(method: "GET", url: url, headers: ["Accept": "application/json"])
        let reply: RemoteReply
        switch transport.send(request, timeoutSeconds: timeout) {
        case .failure(let error): return .failure(error)
        case .success(let value): reply = value
        }
        guard reply.status == 200,
              let document = try? JSONSerialization.jsonObject(with: reply.body) as? [String: Any] else {
            return .failure(.call("target '\(target)': no \(what) at \(url.absoluteString) (HTTP \(reply.status)). "
                + "Is that serve in public mode (--public-url)?"))
        }
        return .success(document)
    }

    private static var timeout: Double { Double(TimingConstants.oauthRemoteDiscoveryTimeoutSeconds) }

    // MARK: - The token request

    /// RFC 6749 §2.3.1: id and secret are form-encoded before they are joined.
    static func basicAuthorization(clientID: String, secret: String) -> String {
        "Basic " + Data("\(formEncoded(clientID)):\(formEncoded(secret))".utf8).base64EncodedString()
    }

    private static func formEncoded(_ text: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }

    private static func token(from endpoint: URL, clientID: String, secret: String, resource: ResourceIdentifier,
                              target: String, transport: any RemoteTransport,
                              now: Date) -> Result<RemoteAccessTokens.Issued, RemoteTargetError> {
        let form = "grant_type=\(OAuthGrantType.clientCredentials.rawValue)&resource=\(formEncoded(resource.canonical))"
        let request = RemoteRequest(url: endpoint, headers: [
            "Content-Type": OAuthHTTP.formMediaType, "Accept": "application/json",
            "Authorization": basicAuthorization(clientID: clientID, secret: secret),
        ], body: Data(form.utf8))
        let reply: RemoteReply
        switch transport.send(request, timeoutSeconds: timeout) {
        case .failure(let error): return .failure(error)
        case .success(let value): reply = value
        }
        let document = (try? JSONSerialization.jsonObject(with: reply.body)) as? [String: Any] ?? [:]
        guard reply.status == 200, let token = document["access_token"] as? String, !token.isEmpty else {
            let code = document["error"] as? String ?? "HTTP \(reply.status)"
            let hint = code == "invalid_client"
                ? " Check the id and secret, and that the client was not removed with `auth client remove`." : ""
            return .failure(.call("target '\(target)': \(endpoint.absoluteString) refused the client "
                + "credentials: \(code).\(hint)"))
        }
        let lifetime = (document["expires_in"] as? NSNumber)?.doubleValue ?? 0
        return .success(RemoteAccessTokens.Issued(token: token, expiresAt: now + max(0, lifetime)))
    }
}
