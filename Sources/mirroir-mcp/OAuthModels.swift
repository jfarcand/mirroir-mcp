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
// ABOUTME: The values the local OAuth server reasons about: clients, grants, codes, issued tokens, protected resources and errors.
// ABOUTME: Pure values; the stores own their lifecycle and the endpoints turn them into HTTP.

import Foundation

/// A grant type a client may be allowed (RFC 6749 §4).
enum OAuthGrantType: String, Codable, CaseIterable, Sendable {
    case authorizationCode = "authorization_code"
    case refreshToken = "refresh_token"
    case clientCredentials = "client_credentials"
}

/// How a client proves itself at the token endpoint (RFC 7591 §2).
enum TokenEndpointAuthMethod: String, Codable, CaseIterable, Sendable {
    /// A public client: no secret, PKCE alone protects its codes.
    case none
    /// The secret in an `Authorization: Basic` header.
    case clientSecretBasic = "client_secret_basic"
    /// The secret in the form body.
    case clientSecretPost = "client_secret_post"
}

/// One client the server knows.
struct OAuthClient: Codable, Equatable, Sendable {

    /// Who made the client, which bounds what it may do.
    enum Registration: String, Codable, Sendable {
        /// Made by the owner with `mirroir-mcp auth client add`; the only
        /// clients allowed the `client_credentials` grant.
        case owner
        /// Registered by the client itself (RFC 7591); never `client_credentials`.
        case dynamic
        /// Described by the client metadata document its `client_id` URL
        /// serves; public, and fetched again once `refreshAt` passes.
        case metadataDocument = "metadata_document"
        /// Part of the server itself, such as the viewer page; never stored.
        case builtIn = "built_in"
    }

    let clientID: String
    /// A name for people: the consent page and `auth client list`.
    let name: String
    let registration: Registration
    let authMethod: TokenEndpointAuthMethod
    /// SHA-256 of the secret of a confidential client; nil for a public one.
    let secretHash: String?
    let grantTypes: [OAuthGrantType]
    /// Exact redirect URIs (loopback port free); empty for a machine client.
    let redirectURIs: [String]
    let createdAt: Date
    /// The client's home page, when it named one.
    var clientURI: String? = nil
    /// When a self-registered client is forgotten unless it is used before;
    /// nil for clients that never expire (owner-made, built in).
    var expiresAt: Date? = nil
    /// When the owner first authorized the client; nil while nobody has.
    var authorizedAt: Date? = nil
    /// When a client metadata document is to be fetched again.
    var refreshAt: Date? = nil
    /// The address group a self-registered client was registered from (an
    /// IPv4 address, an IPv6 /48, as `OAuthRateLimiter.addressKey` names
    /// it): the pending cap is counted per group.
    var registrantGroup: String? = nil

    /// Whether the client must present a secret.
    var isConfidential: Bool { authMethod != .none }

    /// A self-registered client no owner has authorized yet: what the
    /// pending-registration cap counts.
    var isPending: Bool { expiresAt != nil && authorizedAt == nil }

    /// Whether the client may use `grant`. `client_credentials` needs an
    /// owner-made client whatever its record says.
    func mayUse(_ grant: OAuthGrantType) -> Bool {
        guard grantTypes.contains(grant) else { return false }
        return grant != .clientCredentials || registration == .owner
    }

    /// Prefix of an owner-made machine client's id.
    static let machineClientPrefix = "mirroir-client-"

    /// A new machine client named `name`, and its secret, which is shown
    /// once and never stored.
    static func machine(named name: String, now: Date) -> (client: OAuthClient, secret: String) {
        let secret = OAuthSecret.generate(.clientSecret)
        let client = OAuthClient(
            clientID: machineClientPrefix + UUID().uuidString.lowercased(), name: name,
            registration: .owner, authMethod: .clientSecretBasic, secretHash: OAuthSecret.hash(secret),
            grantTypes: [.clientCredentials], redirectURIs: [], createdAt: now)
        return (client, secret)
    }

    /// The id of the viewer page's own client.
    static let viewerClientID = "mirroir-viewer"

    /// The viewer page's client: public, built in, sent back to `redirectURI`
    /// (the page itself) only.
    static func viewer(redirectURI: String) -> OAuthClient {
        OAuthClient(clientID: viewerClientID, name: "mirroir viewer", registration: .builtIn, authMethod: .none,
                    secretHash: nil, grantTypes: [.authorizationCode, .refreshToken], redirectURIs: [redirectURI],
                    createdAt: Date(timeIntervalSince1970: 0))
    }
}

/// A resource the server issues tokens for, and the one scope that reaches it.
struct ProtectedResource: Equatable, Sendable {
    let identifier: ResourceIdentifier
    let scope: String
    /// The one client that may be issued tokens for it, or nil for any client.
    var reservedFor: String? = nil

    /// Whether `clientID` may be issued tokens for this resource.
    func admits(clientID: String) -> Bool {
        reservedFor == nil || reservedFor == clientID
    }
}

/// An OAuth error response (RFC 6749 §4.1.2.1, §5.2; RFC 8707 §2; RFC 7009 §2.2.1).
struct OAuthError: Error, Equatable, Sendable {

    enum Code: String, Sendable {
        case invalidRequest = "invalid_request"
        case invalidClient = "invalid_client"
        case invalidGrant = "invalid_grant"
        case unauthorizedClient = "unauthorized_client"
        case unsupportedGrantType = "unsupported_grant_type"
        case unsupportedResponseType = "unsupported_response_type"
        case invalidScope = "invalid_scope"
        case invalidTarget = "invalid_target"
        case accessDenied = "access_denied"
        /// RFC 7591 §3.2.2: a registration's metadata is refused.
        case invalidClientMetadata = "invalid_client_metadata"
        /// RFC 7591 §3.2.2: a registration's redirect URI is refused.
        case invalidRedirectURI = "invalid_redirect_uri"
        case serverError = "server_error"
    }

    let code: Code
    /// A sentence for the developer reading the response; never a secret.
    let description: String

    init(_ code: Code, _ description: String) {
        self.code = code
        self.description = description
    }

    /// The status a JSON response with this error carries. `invalid_client`
    /// becomes 401 only where the client authenticated with a header
    /// (`OAuthHTTP.error`), because a 401 must carry a challenge.
    var status: Int {
        code == .serverError ? 500 : 400
    }
}

/// The scopes a token carries, written the way OAuth sends them: sorted,
/// space separated.
enum OAuthScope {

    /// Asked for so a client is given a refresh token; refresh tokens are
    /// always issued, so it grants nothing more.
    static let offlineAccess = "offline_access"

    /// The names in a `scope` parameter; nil when it is malformed.
    static func parse(_ text: String) -> Set<String>? {
        let names = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard !names.isEmpty, names.allSatisfy({ !$0.isEmpty && $0.unicodeScalars.allSatisfy(isScopeCharacter) })
        else { return nil }
        return Set(names)
    }

    /// `scope` as a parameter value.
    static func render(_ scope: Set<String>) -> String {
        scope.sorted().joined(separator: " ")
    }

    /// RFC 6749 §3.3 `NQCHAR`.
    private static func isScopeCharacter(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value == 0x21 || (0x23...0x5B).contains(scalar.value) || (0x5D...0x7E).contains(scalar.value)
    }
}

/// One authorization the owner gave a client, and the refresh-token family
/// it carries. Persisted in `grants.json`, hashes only.
struct OAuthGrant: Codable, Equatable, Sendable {
    let grantID: String
    let clientID: String
    let scope: [String]
    /// The canonical `ResourceIdentifier` every token of the grant is bound to.
    let resource: String
    let createdAt: Date
    /// The grant ends here however often it is refreshed.
    let familyExpiresAt: Date
    /// SHA-256 of the one refresh token that works now.
    var refreshHash: String
    var refreshExpiresAt: Date
    /// Hashes of the refresh tokens already used: presenting one again means
    /// it was stolen, and revokes the grant.
    var retiredRefreshHashes: [String]
    var lastUsedAt: Date

    /// When the client loses access unless it renews before: a renewal moves this on, never
    /// past `familyExpiresAt`.
    var endsAt: Date { min(refreshExpiresAt, familyExpiresAt) }
}

/// An authorization code waiting to be exchanged. Memory only.
struct AuthorizationCodeRecord: Equatable, Sendable {
    let clientID: String
    let redirectURI: String
    let codeChallenge: String
    let scope: Set<String>
    let resource: ResourceIdentifier
    /// The grant the exchange creates; a replayed code revokes it.
    let grantID: String
    let expiresAt: Date
}

/// What the token endpoint hands a client.
struct TokenIssue: Equatable, Sendable {
    let accessToken: String
    let expiresIn: Int
    /// Nil for `client_credentials`, which gets an access token only.
    let refreshToken: String?
    let scope: Set<String>
}
