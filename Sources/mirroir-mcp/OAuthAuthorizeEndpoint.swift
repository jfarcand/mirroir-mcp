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
// ABOUTME: GET and POST /oauth/authorize: validate the request in a fixed order, show the owner's form, answer with a code.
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
    let owner: any OwnerAuthenticating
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

    /// The authorization request's own parameters, carried through the form.
    static let requestParameters: Set<String> = [
        "client_id", "redirect_uri", "response_type", "scope", "state",
        "code_challenge", "code_challenge_method", "resource",
    ]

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
        /// The request's parameters, for the form's hidden fields.
        let parameters: [String: String]
    }

    /// The outcome of the checks.
    enum Check: Equatable, Sendable {
        case approved(Approved)
        /// Shown to the browser: the client or redirect URI is not verified.
        case page(HTTPResponse)
        /// Sent back to the verified redirect URI.
        case redirect(OAuthError, redirectURI: String, state: String?)
    }

    /// Answer `request`, a GET (show the form) or a POST (the owner's answer).
    static func respond(to request: HTTPRequest, peer: PeerAddress, context: OAuthServerContext) -> HTTPResponse {
        switch request.method {
        case "GET":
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
                return OAuthPages.consent(consent(approved, context: context, notice: nil))
            }
        case "POST":
            return decide(request, peer: peer, context: context)
        default:
            return OAuthHTTP.methodNotAllowed(["GET", "POST"])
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
            guard RedirectURIRules.matchesAny(requested: redirectURI, registered: known.redirectURIs) else {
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
            resource: resource, codeChallenge: challenge,
            parameters: parameters.filter { requestParameters.contains($0.key) }))
    }

    private static var invalidRedirect: Check {
        .page(OAuthPages.message(400, title: "Invalid redirect",
                                 text: "The redirect_uri is not one this application registered."))
    }

    /// The owner's POST: check the origin, re-run every check, then deny, or
    /// authenticate the owner and issue a code.
    private static func decide(_ request: HTTPRequest, peer: PeerAddress, context: OAuthServerContext) -> HTTPResponse {
        guard let origin = request.headers["origin"].flatMap(RedirectURIRules.origin(of:)),
              origin == RedirectURIRules.origin(of: context.issuer) else {
            return OAuthPages.message(403, title: "Refused",
                                      text: "The form must be sent from this server's own page.")
        }
        let fields: [String: String]
        switch OAuthHTTP.formFields(of: request) {
        case .success(let decoded): fields = decoded
        case .failure(let error):
            return OAuthPages.message(400, title: "Invalid request", text: error.description)
        }
        let approved: Approved
        switch check(fields.filter { requestParameters.contains($0.key) }, context: context) {
        case .page(let page): return page
        case .redirect(let error, let uri, let state):
            return redirect(to: uri, status: 303, error: error, state: state, issuer: context.issuer)
        case .approved(let checked): approved = checked
        }
        switch fields[OAuthPages.actionField] {
        case OAuthPages.denyAction where !approved.verified:
            return OAuthPages.message(200, title: "Denied", text: "The application was not given access.")
        case OAuthPages.denyAction:
            return redirect(to: approved.redirectURI, status: 303,
                            error: OAuthError(.accessDenied, "The owner denied the request."),
                            state: approved.state, issuer: context.issuer)
        case OAuthPages.approveAction:
            return approve(approved, fields: fields, peer: peer, context: context)
        default:
            return OAuthPages.message(400, title: "Invalid request", text: "Choose Approve or Deny.")
        }
    }

    private static func approve(_ approved: Approved, fields: [String: String], peer: PeerAddress,
                                context: OAuthServerContext) -> HTTPResponse {
        switch context.owner.authenticate(fields, peer: peer) {
        case .owner:
            if let page = MetadataDocumentClients.confirm(approved, context: context) { return page }
            if approved.client.isPending { recordApproval(of: approved.client, context: context) }
            let code = context.grants.issueCode(
                clientID: approved.client.clientID, redirectURI: approved.redirectURI,
                codeChallenge: approved.codeChallenge, scope: approved.scope,
                resource: approved.resource.identifier)
            var parameters = [("code", code)]
            if let state = approved.state { parameters.append(("state", state)) }
            parameters.append(("iss", context.issuer))
            return seeOther(appending(parameters, to: approved.redirectURI), status: 303)
        case .refused:
            return OAuthPages.consent(consent(approved, context: context, notice: "That key is not right."),
                                      status: 403)
        case .throttled(let retryAfter):
            return OAuthPages.message(429, title: "Too many attempts",
                                      text: "Wait \(retryAfter) seconds, then try again.",
                                      headers: ["Retry-After": String(retryAfter)])
        case .unavailable(let reason):
            return OAuthPages.message(503, title: "Not set up", text: reason)
        }
    }

    /// The owner approved a waiting client: it stops being pending now, not
    /// at its code exchange, so no registration flood can push it out while
    /// the client is on its way to the token endpoint.
    private static func recordApproval(of client: OAuthClient, context: OAuthServerContext) {
        do {
            try context.clients.recordUse(id: client.clientID)
        } catch {
            DebugLog.persist("oauth", "the approval of client \(client.clientID) could not be recorded: \(error)")
        }
    }

    private static func consent(_ approved: Approved, context: OAuthServerContext,
                                notice: String?) -> OAuthPages.Consent {
        OAuthPages.Consent(
            clientName: approved.client.name, clientID: approved.client.clientID,
            redirectHost: RedirectURIRules.host(of: approved.redirectURI) ?? approved.redirectURI,
            resource: approved.resource.identifier.canonical, scope: OAuthScope.render(approved.scope),
            loopbackOnly: approved.client.redirectURIs.allSatisfy(RedirectURIRules.isLoopback),
            hiddenFields: approved.parameters, ownerFields: context.owner.formFields, notice: notice,
            redirectOrigin: RedirectURIRules.origin(of: approved.redirectURI) ?? "")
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
        let query = parameters.map { "\($0.0)=\(encode($0.1))" }.joined(separator: "&")
        return uri + (uri.contains("?") ? "&" : "?") + query
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    private static func seeOther(_ location: String, status: Int) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Location": location, "Cache-Control": "no-store",
                                               "Referrer-Policy": "same-origin"])
    }
}
