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
// ABOUTME: POST /oauth/register, dynamic client registration (RFC 7591) for public and confidential code-flow clients.
// ABOUTME: Self-registered clients get authorization_code and refresh_token only; pending ones are capped per address, and expire.

import Foundation
import HelperLib

/// Dynamic client registration. Anyone may register, so what a registration
/// can obtain is bounded: the code flow only (the owner still approves each
/// authorization), never `client_credentials`; at most
/// `oauthMaxPendingRegistrationsPerAddress` registrations from one address
/// group wait for an owner at once (past it that group's oldest waiting one
/// is forgotten, never another group's), at most
/// `oauthMaxPendingRegistrationsTotal` from all of them (past it a
/// registration is refused with 429 until one expires), and an unused one
/// is forgotten.
enum OAuthRegistration {

    /// Prefix of a self-registered client's id.
    static let clientIDPrefix = "mirroir-dcr-"

    /// The grants a client may register for itself.
    static let selfRegistrableGrants: Set<OAuthGrantType> = [.authorizationCode, .refreshToken]

    /// The method a registration that names none gets (RFC 7591 §2).
    static let defaultAuthMethod = TokenEndpointAuthMethod.clientSecretBasic

    /// What a valid registration request asks for.
    struct Request: Equatable, Sendable {
        let redirectURIs: [String]
        let authMethod: TokenEndpointAuthMethod
        let name: String?
        let clientURI: String?
    }

    /// Answer a registration request.
    static func respond(to request: HTTPRequest, peer: PeerAddress, context: OAuthServerContext) -> HTTPResponse {
        guard request.method == "POST" else { return OAuthHTTP.methodNotAllowed(["POST"]) }
        let mediaType = request.headers["content-type"]?
            .split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespaces).lowercased()
        guard mediaType == "application/json" else {
            return OAuthHTTP.error(OAuthError(.invalidRequest, "The body must be application/json."))
        }
        let parsed: Request
        switch parse(request.body) {
        case .failure(let error): return OAuthHTTP.error(error)
        case .success(let valid): parsed = valid
        }
        return register(parsed, from: peer, context: context)
    }

    /// Check a registration body (RFC 7591 §2, §3.2.2).
    static func parse(_ body: Data) -> Result<Request, OAuthError> {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return .failure(OAuthError(.invalidClientMetadata, "The body is not a JSON object."))
        }
        guard let uris = object["redirect_uris"] as? [String], !uris.isEmpty else {
            return .failure(OAuthError(.invalidRedirectURI, "redirect_uris must list at least one URI."))
        }
        guard uris.count <= TimingConstants.oauthMaxRedirectURIs else {
            return .failure(OAuthError(.invalidRedirectURI, "Too many redirect_uris."))
        }
        guard uris.allSatisfy(RedirectURIRules.isAcceptable) else {
            return .failure(OAuthError(.invalidRedirectURI,
                                       "Each redirect URI must be https, or http on a loopback address."))
        }
        var method = defaultAuthMethod
        if let named = object["token_endpoint_auth_method"] {
            guard let text = named as? String, let known = TokenEndpointAuthMethod(rawValue: text) else {
                return .failure(OAuthError(.invalidClientMetadata, "token_endpoint_auth_method must be none, "
                    + "client_secret_basic or client_secret_post."))
            }
            method = known
        }
        if let grants = object["grant_types"] {
            guard let names = grants as? [String],
                  names.allSatisfy({ OAuthGrantType(rawValue: $0).map(selfRegistrableGrants.contains) ?? false })
            else {
                return .failure(OAuthError(.invalidClientMetadata,
                                           "Only authorization_code and refresh_token may be registered."))
            }
        }
        if let responses = object["response_types"] {
            guard let names = responses as? [String], names.allSatisfy({ $0 == "code" }) else {
                return .failure(OAuthError(.invalidClientMetadata, "Only the code response type is supported."))
            }
        }
        var texts: [String: String] = [:]
        for field in ["client_name", "client_uri"] {
            guard let value = object[field] else { continue }
            guard let text = value as? String,
                  !text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
                return .failure(OAuthError(.invalidClientMetadata, "\(field) must be text without control characters."))
            }
            texts[field] = text
        }
        return .success(Request(redirectURIs: uris, authMethod: method,
                                name: texts["client_name"].map { String($0.prefix(TimingConstants.oauthMaxClientNameLength)) },
                                clientURI: texts["client_uri"]))
    }

    /// Store a checked request and answer 201 with the client's metadata, and
    /// its secret when it is confidential (shown this once). `registrant`'s
    /// address group, as the rate limiter counts it, is the client's share
    /// of the pending quota.
    static func register(_ request: Request, from registrant: PeerAddress,
                         context: OAuthServerContext) -> HTTPResponse {
        let issuedAt = context.clients.currentDate
        let expiresAt = issuedAt + context.clients.inactivityLifetime
        var secret: String?
        if request.authMethod != .none { secret = OAuthSecret.generate(.clientSecret) }
        let name = request.name ?? request.redirectURIs.first.flatMap(RedirectURIRules.host(of:)) ?? "Application"
        let client = OAuthClient(
            clientID: clientIDPrefix + UUID().uuidString.lowercased(), name: name, registration: .dynamic,
            authMethod: request.authMethod, secretHash: secret.map(OAuthSecret.hash),
            grantTypes: [.authorizationCode, .refreshToken], redirectURIs: request.redirectURIs,
            createdAt: issuedAt, clientURI: request.clientURI ?? context.issuer, expiresAt: expiresAt,
            registrantGroup: OAuthRateLimiter.addressKey(registrant.host))
        do {
            try context.clients.add(client, pendingQuota: .standard)
        } catch OAuthClientStore.ChangeError.pendingRegistrationsFull(let retryAfter) {
            return OAuthHTTP.rateLimited(retryAfter: retryAfter)
        } catch {
            DebugLog.persist("oauth", "a registration could not be stored: \(error)")
            return OAuthHTTP.error(OAuthError(.serverError, "The registration could not be stored."))
        }
        var body: [String: Any] = [
            "client_id": client.clientID,
            "client_id_issued_at": Int(issuedAt.timeIntervalSince1970),
            "token_endpoint_auth_method": client.authMethod.rawValue,
            "redirect_uris": client.redirectURIs,
            "grant_types": client.grantTypes.map(\.rawValue),
            "response_types": ["code"],
            "client_name": client.name,
            "client_uri": client.clientURI ?? context.issuer,
        ]
        if let secret {
            body["client_secret"] = secret
            body["client_secret_expires_at"] = Int(expiresAt.timeIntervalSince1970)
        }
        return OAuthHTTP.json(201, body, headers: OAuthHTTP.noStore)
    }
}
