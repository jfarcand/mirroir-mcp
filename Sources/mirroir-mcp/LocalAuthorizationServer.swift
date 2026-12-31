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
// ABOUTME: mirroir's own OAuth 2.1 authorization server: owns the stores, routes its paths, and verifies the tokens it issued.
// ABOUTME: One instance per serve process; its gates guard the public listeners with a strict RFC 8707 audience check.

import Foundation
import HelperLib

/// The local authorization server and token verifier. It answers the
/// well-known metadata and `/oauth/*`, rate-limited per address, and checks
/// bearer tokens for the resources it protects. A token is admitted only for
/// the resource it was issued for, and only while its client is registered.
final class LocalAuthorizationServer: AuthorizationServing, AccessTokenVerifying, @unchecked Sendable {

    /// Why the server could not be set up.
    enum SetupError: LocalizedError, Equatable {
        case invalidIssuer(String)
        case noResource
        case resourceOnAnotherHost(String)

        var errorDescription: String? {
            switch self {
            case .invalidIssuer(let issuer):
                return "\(issuer) is not an issuer: it must be an https URL with a host and no path."
            case .noResource:
                return "The authorization server protects no resource."
            case .resourceOnAnotherHost(let resource):
                return "\(resource) is not on the issuer's host."
            }
        }
    }

    let issuer: URL
    let context: OAuthServerContext
    private let limiter: OAuthRateLimiter
    /// Every path this server answers, with what answers it.
    private let routes: [String: Route]

    /// - Parameters:
    ///   - issuer: The public URL: https, a host, no path.
    ///   - resources: What tokens are issued for; the first is the default.
    ///   - directory: The OAuth state directory (`OAuthStateFile.defaultDirectory` in production).
    ///   - approvals: Where a checked authorization request waits for the code the owner's Mac shows.
    ///   - builtInClients: Clients that are part of the server, such as the viewer page.
    ///   - metadataFetcher: Reads client metadata documents once the owner approved.
    /// - Throws: `SetupError`, or a state-file error for files that cannot be trusted.
    init(issuer: URL, resources: [ProtectedResource], directory: String,
         approvals: ApprovalDesk.BrowserSide, builtInClients: [OAuthClient] = [],
         metadataFetcher: any ClientMetadataFetching = ClientMetadataFetcher(),
         limiter: OAuthRateLimiter = OAuthRateLimiter(),
         now: @escaping @Sendable () -> Date = { Date() },
         uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) throws {
        guard let canonical = ResourceIdentifier(issuer.absoluteString), canonical.url?.path.isEmpty == true,
              let canonicalURL = canonical.url else {
            throw SetupError.invalidIssuer(issuer.absoluteString)
        }
        guard !resources.isEmpty else { throw SetupError.noResource }
        for resource in resources where resource.identifier.url?.host != canonicalURL.host {
            throw SetupError.resourceOnAnotherHost(resource.identifier.canonical)
        }
        self.issuer = canonicalURL
        self.limiter = limiter
        self.context = OAuthServerContext(
            issuer: canonical.canonical, resources: resources,
            clients: try OAuthClientStore(directory: directory, builtIn: builtInClients, now: now, uptime: uptime),
            grants: try OAuthGrantStore(directory: directory, now: now, uptime: uptime),
            access: try AppAccessStore(directory: directory, starts: true, uptime: uptime),
            approvals: approvals, metadataFetcher: metadataFetcher)
        self.routes = Self.routes(for: resources)
        context.grants.onRevoke { [access = context.access] grantID in
            do { try access.remove([grantID]) } catch {
                DebugLog.persist("oauth", "the rules of a revoked grant could not be removed: \(error)")
            }
        }
    }

    /// The gate a listener serving `resource` puts in front of it.
    func gate(for resource: ProtectedResource) -> AccessGate? {
        guard let metadataURL = OAuthMetadata.protectedResourceURL(for: resource.identifier) else { return nil }
        return AccessGate(credential: .oauth(verifier: self, resource: resource.identifier,
                                             metadataURL: metadataURL, scope: resource.scope))
    }

    // MARK: - AuthorizationServing

    var paths: [String] { routes.keys.sorted() }

    func owns(path: String) -> Bool {
        routes[path] != nil
    }

    func respond(to request: HTTPRequest, peer: PeerAddress) -> HTTPResponse {
        guard let route = routes[request.path] else {
            return .text(404, "Not found.")
        }
        if case .limited(let retryAfter) = limiter.admit(route.limit, from: peer) {
            return OAuthHTTP.rateLimited(retryAfter: retryAfter)
        }
        guard request.body.count <= TimingConstants.oauthMaxBodyBytes else { return OAuthHTTP.bodyTooLarge }
        switch route {
        case .authorizationServerMetadata:
            return metadata(request, OAuthMetadata.authorizationServer(issuer: context.issuer,
                                                                       resources: context.resources))
        case .protectedResourceMetadata(let resource):
            return metadata(request, OAuthMetadata.protectedResource(resource, issuer: context.issuer))
        case .authorize:
            return OAuthAuthorizeEndpoint.respond(to: request, peer: peer, context: context)
        case .approval:
            return OAuthApprovalEndpoint.respond(to: request, context: context)
        case .token:
            return allowingOwnOrigin(request, OAuthTokenEndpoint.respond(to: request, context: context))
        case .revoke:
            return OAuthTokenEndpoint.revoke(request, context: context)
        case .register:
            return OAuthRegistration.respond(to: request, peer: peer, context: context)
        }
    }

    /// `response` readable by a script on the issuer's own origin, the viewer
    /// page, and by no other origin (no `Access-Control-Allow-Origin` then).
    private func allowingOwnOrigin(_ request: HTTPRequest, _ response: HTTPResponse) -> HTTPResponse {
        var response = response
        response.headers["Vary"] = "Origin"
        if request.headers["origin"] == context.issuer {
            response.headers["Access-Control-Allow-Origin"] = context.issuer
        }
        return response
    }

    /// Notice grants the `auth` command revoked in the other process, and
    /// tell the revoke hooks, without waiting for a request to come in.
    func noticeExternalRevocations() {
        context.grants.noticeExternalChanges()
    }

    // MARK: - AccessTokenVerifying

    func verify(bearer: String, for resource: ResourceIdentifier) -> TokenVerdict {
        guard case .valid(let grant) = context.grants.verify(bearer: bearer, for: resource),
              context.clients.client(id: grant.clientID) != nil else { return .invalid }
        return .valid(grant)
    }

    /// Asked at each action of a running call too, so a withdrawn grant or a removed client stops it.
    func rules(for grantID: String) -> CallerRules {
        let clientID = grantID.hasPrefix(OAuthGrantStore.clientGrantPrefix)
            ? String(grantID.dropFirst(OAuthGrantStore.clientGrantPrefix.count)) : context.grants.clientID(ofGrant: grantID)
        guard let clientID, context.clients.client(id: clientID) != nil else { return .removed }
        return context.access.rules(for: grantID)
    }

    func onRevoke(_ hook: @escaping @Sendable (String) -> Void) {
        context.grants.onRevoke(hook)
    }

    // MARK: - Routing

    private enum Route {
        case authorizationServerMetadata
        case protectedResourceMetadata(ProtectedResource)
        case authorize
        /// The page of one stored authorization request.
        case approval
        case token
        case revoke
        case register

        var limit: OAuthRateLimiter.Endpoint {
            switch self {
            case .authorizationServerMetadata, .protectedResourceMetadata: return .metadata
            case .authorize: return .authorize
            case .approval: return .approval
            case .token, .revoke: return .token
            case .register: return .register
            }
        }
    }

    /// The one table `paths`, `owns(path:)` and `respond(to:peer:)` read. The
    /// root metadata document describes the first resource; each resource
    /// also has its own.
    private static func routes(for resources: [ProtectedResource]) -> [String: Route] {
        var routes: [String: Route] = [
            OAuthMetadata.authorizationServerPath: .authorizationServerMetadata,
            OAuthMetadata.authorizePath: .authorize,
            OAuthMetadata.approvalPath: .approval,
            OAuthMetadata.tokenPath: .token,
            OAuthMetadata.revokePath: .revoke,
            OAuthMetadata.registerPath: .register,
        ]
        for resource in resources.reversed() {
            routes[OAuthMetadata.protectedResourcePath(for: resource.identifier)] = .protectedResourceMetadata(resource)
        }
        if let first = resources.first {
            routes[OAuthMetadata.protectedResourcePath] = .protectedResourceMetadata(first)
        }
        return routes
    }

    /// A well-known document: public, cacheable for a few minutes, readable cross-origin.
    private func metadata(_ request: HTTPRequest, _ document: [String: Any]) -> HTTPResponse {
        guard request.method == "GET" else { return OAuthHTTP.methodNotAllowed(["GET"]) }
        return OAuthHTTP.json(200, document, headers: [
            "Access-Control-Allow-Origin": "*",
            "Cache-Control": "max-age=\(OAuthMetadata.cacheSeconds)",
        ])
    }
}
