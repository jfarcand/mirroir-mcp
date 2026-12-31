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
// ABOUTME: GET /oauth/authorize: validate the request in a fixed order, then store it for the owner's approval.
// ABOUTME: Until the client and its redirect URI are verified, every error is a page; after, it goes back with `iss`.

import Foundation
import HelperLib

/// What every OAuth endpoint reads: who the server is, what it protects, and its stores.
struct OAuthServerContext: Sendable {
    /// The issuer, exactly as clients discover it: no path, no trailing slash.
    let issuer: String
    /// The resources tokens are issued for; the first is the default.
    let resources: [ProtectedResource]
    let clients: OAuthClientStore
    let grants: OAuthGrantStore
    /// What the owner lets each grant do.
    let access: AppAccessStore
    /// Where a checked request waits for the owner. This side never reads a
    /// code: it approves a request only with the code its browser sends back.
    let approvals: ApprovalDesk.BrowserSide
    /// Reads the metadata document of a client whose id is a URL.
    let metadataFetcher: any ClientMetadataFetching

    /// The served resource `text` names, after canonicalization.
    func resource(named text: String) -> ProtectedResource? {
        guard let identifier = ResourceIdentifier(text) else { return nil }
        return resources.first { $0.identifier == identifier }
    }

    /// Whether `clientID` may be issued tokens for `resource`. A resource
    /// reserved to a client is that client's alone, and that client gets
    /// tokens for its reserved resources only.
    func issues(_ resource: ProtectedResource, to clientID: String) -> Bool {
        guard resources.contains(where: { $0.reservedFor == clientID }) else { return resource.admits(clientID: clientID) }
        return resource.reservedFor == clientID
    }

    /// The resource a client that names none gets: the first it may be issued tokens for.
    func defaultResource(for clientID: String) -> ProtectedResource? {
        resources.first { issues($0, to: clientID) }
    }
}

/// The authorization endpoint (RFC 6749 §4.1.1, OAuth 2.1, RFC 9207 `iss`).
enum OAuthAuthorizeEndpoint {

    /// A request that passed every check.
    struct Approved: Equatable, Sendable {
        /// The client; for a metadata document not fetched yet, a stand-in
        /// built from its URL and the requested redirect URI.
        let client: OAuthClient
        /// Whether the client and its redirect URI are confirmed. Until they
        /// are, nothing is sent to the redirect URI, an error included.
        let verified: Bool
        let redirectURI: String
        let state: String?
        let scope: Set<String>
        let resource: ProtectedResource
        let codeChallenge: String
        /// What the owner will let the app do, chosen on the Mac while the request waits.
        var rules = CallerRules.lookOnly

        /// The host the browser goes back to, which the owner must recognise.
        var redirectHost: String { RedirectURIRules.host(of: redirectURI) ?? redirectURI }

        /// Whether the client's name was given by the owner or ships with the
        /// server. A client that registered itself, or a metadata document,
        /// chose its own name: it is shown as a claim.
        var nameIsVerified: Bool { client.registration == .owner || client.registration == .builtIn }

        /// Every redirect the client registered is on the machine its browser
        /// runs on: a local app, not a web service, receives the authorization.
        var loopbackOnly: Bool { client.redirectURIs.allSatisfy(RedirectURIRules.isLoopback) }
    }

    /// The outcome of the checks.
    enum Check: Equatable, Sendable {
        case approved(Approved)
        /// Shown to the browser: the client or redirect URI is not verified.
        case page(HTTPResponse)
        /// Sent back to the verified redirect URI.
        case redirect(OAuthError, redirectURI: String, state: String?)
    }

    /// Answer `request`. A request that passes every check is stored for a
    /// browser window's own navigation only: a page's image, script request,
    /// frame or prefetch opens nothing. It is stored the same way whether or
    /// not someone waits on the Mac, so the answer says nothing of the owner.
    /// The answer that stores it gives the browser the cookie its page will
    /// ask for; a browser that already holds one keeps it, so its other
    /// pages stay good.
    static func respond(to request: HTTPRequest, peer: PeerAddress, context: OAuthServerContext) -> HTTPResponse {
        guard request.method == "GET" else { return OAuthHTTP.methodNotAllowed(["GET"]) }
        let parameters: [String: String]
        do {
            parameters = try URLFormCodec.decode(request.query)
        } catch {
            return OAuthPages.message(400, title: "Invalid request", text: error.localizedDescription)
        }
        switch check(parameters, context: context) {
        case .page(let page): return page
        case .redirect(let error, let uri, let state):
            return redirect(to: uri, status: 302, error: error, state: state, issuer: context.issuer)
        case .approved(let approved):
            guard isTopLevelNavigation(request), !isPrefetch(request) else {
                return OAuthPages.message(400, title: "Invalid request", text: "Open this address in a browser window.")
            }
            let browser = ApprovalCookie.value(in: request) ?? ApprovalCookie.freshValue()
            switch context.approvals.open(approved, peer: peer, browser: browser) {
            case .full:
                let minutes = TimingConstants.oauthApprovalLifetimeSeconds / ApprovalPrompt.secondsPerMinute
                return OAuthPages.message(
                    503, title: "Too many requests",
                    text: "Too many requests are waiting for approval on this Mac. Each one clears when it is "
                        + "answered on the Mac, or after \(minutes) minutes. Then start again from the application.",
                    headers: ["Retry-After": String(TimingConstants.oauthApprovalFullRetrySeconds)])
            case .opened(let handle):
                var stored = seeOther(OAuthApprovalEndpoint.location(of: handle), status: 303)
                stored.headers["Set-Cookie"] = ApprovalCookie.header(browser)
                return stored
            }
        }
    }

    /// Whether a browser says `request` is a window's own navigation. A
    /// browser that sends neither header, or a client that is not one, passes.
    static func isTopLevelNavigation(_ request: HTTPRequest) -> Bool {
        let mode = request.headers["sec-fetch-mode"]
        let destination = request.headers["sec-fetch-dest"]
        return (mode == nil || mode == "navigate") && (destination == nil || destination == "document")
    }

    /// Whether a browser fetches `request` ahead of a navigation that may
    /// never happen: `Sec-Purpose: prefetch` (or `prefetch;prerender`), or
    /// the older `Purpose: prefetch`. Such a request stores nothing, so it
    /// cannot take one of an address's places.
    static func isPrefetch(_ request: HTTPRequest) -> Bool {
        [request.headers["sec-purpose"], request.headers["purpose"]].contains { header in
            guard let header else { return false }
            let first = header.split(whereSeparator: { $0 == ";" || $0 == "," }).first ?? ""
            return first.trimmingCharacters(in: .whitespaces).lowercased() == "prefetch"
        }
    }

    /// Run the checks in order. The client and redirect URI come first:
    /// before both are verified nothing may be redirected anywhere. A client
    /// id that is a metadata document URL not fetched yet passes on its URL
    /// alone; the document is fetched only once the owner approved.
    static func check(_ parameters: [String: String], context: OAuthServerContext) -> Check {
        guard let clientID = parameters["client_id"], !clientID.isEmpty else {
            return .page(OAuthPages.message(400, title: "Invalid request", text: "The request names no client_id."))
        }
        let unknown = Check.page(OAuthPages.message(400, title: "Unknown application",
                                                    text: "This application is not registered with this Mac."))
        let redirectURI = parameters["redirect_uri"] ?? ""
        let client: OAuthClient
        let verified: Bool
        if let known = context.clients.client(id: clientID) {
            guard known.mayUse(.authorizationCode) else { return unknown }
            // A redirect stored under older rules matches by its text: it must still be one that
            // may be registered now, so the host the owner is shown is whole and is what it looks like.
            guard RedirectURIRules.matchesAny(requested: redirectURI, registered: known.redirectURIs),
                  RedirectURIRules.isAcceptable(redirectURI) else {
                return invalidRedirect
            }
            (client, verified) = (known, true)
        } else if case .success(let url) = CIMDDocument.checkURL(clientID) {
            guard RedirectURIRules.isAcceptable(redirectURI) else { return invalidRedirect }
            client = OAuthClient(
                clientID: clientID, name: url.host ?? clientID, registration: .metadataDocument, authMethod: .none,
                secretHash: nil, grantTypes: [.authorizationCode, .refreshToken], redirectURIs: [redirectURI],
                createdAt: context.clients.currentDate)
            verified = false
        } else {
            return unknown
        }
        let rawState = parameters["state"]
        let stateIsSafe = rawState.map {
            $0.utf8.count <= TimingConstants.oauthMaxStateBytes
                && !$0.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
        } ?? true
        let state = stateIsSafe ? rawState : nil
        func fail(_ code: OAuthError.Code, _ text: String) -> Check {
            guard verified else { return .page(OAuthPages.message(400, title: "Invalid request", text: text)) }
            return .redirect(OAuthError(code, text), redirectURI: redirectURI, state: state)
        }
        guard stateIsSafe, OAuthHTTP.fieldWithControlCharacter(parameters) == nil else {
            return fail(.invalidRequest, "A parameter holds a control character, or state is too long.")
        }
        guard parameters["response_type"] == "code" else {
            return fail(.unsupportedResponseType, "Only response_type=code is supported.")
        }
        let named = parameters["resource"]
        guard let resource = named == nil ? context.defaultResource(for: clientID) : named.flatMap(context.resource(named:)),
              context.issues(resource, to: clientID) else {
            return fail(.invalidTarget, "The resource is not served here, or not to this application.")
        }
        var scope: Set<String> = [resource.scope]
        if let text = parameters["scope"] {
            guard let requested = OAuthScope.parse(text),
                  requested.isSubset(of: [resource.scope, OAuthScope.offlineAccess]) else {
                return fail(.invalidScope, "The scope is not one this resource grants.")
            }
            scope.formUnion(requested)
        }
        guard let challenge = parameters["code_challenge"], PKCE.isWellFormed(challenge) else {
            return fail(.invalidRequest, "A well-formed code_challenge is required (PKCE).")
        }
        guard parameters["code_challenge_method"] == PKCE.method else {
            return fail(.invalidRequest, "code_challenge_method must be \(PKCE.method).")
        }
        return .approved(Approved(
            client: client, verified: verified, redirectURI: redirectURI, state: state, scope: scope,
            resource: resource, codeChallenge: challenge))
    }

    private static var invalidRedirect: Check {
        .page(OAuthPages.message(400, title: "Unregistered return address",
                                 text: "This application asked to return to an address it did not register."))
    }

    /// An error sent back to the client, always with `iss` (RFC 9207).
    static func redirect(to uri: String, status: Int, error: OAuthError, state: String?,
                         issuer: String) -> HTTPResponse {
        var parameters = [("error", error.code.rawValue), ("error_description", error.description)]
        if let state { parameters.append(("state", state)) }
        parameters.append(("iss", issuer))
        return seeOther(appending(parameters, to: uri), status: status)
    }

    /// `uri` with `parameters` added to its query, each value percent-encoded.
    static func appending(_ parameters: [(String, String)], to uri: String) -> String {
        let query = parameters.map { "\($0.0)=\(URLFormCodec.encode($0.1))" }.joined(separator: "&")
        return uri + (uri.contains("?") ? "&" : "?") + query
    }

    static func seeOther(_ location: String, status: Int) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Location": location, "Cache-Control": "no-store",
                                               "Referrer-Policy": "no-referrer"])
    }
}
