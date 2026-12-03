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
// ABOUTME: POST /oauth/token (authorization_code, refresh_token, client_credentials) and POST /oauth/revoke (RFC 7009).
// ABOUTME: Form bodies only; every answer is uncacheable JSON with an RFC 6749 error code when refused.

import Foundation
import HelperLib

/// The token and revocation endpoints. The client is authenticated before
/// the grant is looked at, and may use only the grants it was registered for;
/// `client_credentials` belongs to owner-made machine clients alone.
enum OAuthTokenEndpoint {

    /// What a successful token response says the token is.
    static let tokenType = "Bearer"

    /// Answer a token request.
    static func respond(to request: HTTPRequest, context: OAuthServerContext) -> HTTPResponse {
        guard request.method == "POST" else { return OAuthHTTP.methodNotAllowed(["POST"]) }
        let fields: [String: String]
        let presented: OAuthClientAuthentication.Presented
        let client: OAuthClient
        switch authenticate(request, context: context) {
        case .refused(let refusal): return refusal
        case .authenticated(let form, let credentials, let authenticated):
            (fields, presented, client) = (form, credentials, authenticated)
        }
        guard let grantText = fields["grant_type"] else {
            return OAuthHTTP.error(OAuthError(.invalidRequest, "Missing grant_type."))
        }
        guard let grant = OAuthGrantType(rawValue: grantText) else {
            return OAuthHTTP.error(OAuthError(.unsupportedGrantType, "Unsupported grant_type."))
        }
        guard client.mayUse(grant) else {
            return OAuthHTTP.error(OAuthError(.unauthorizedClient, "This client may not use \(grantText)."))
        }
        let issued: Result<TokenIssue, OAuthError>
        switch grant {
        case .authorizationCode: issued = exchangeCode(fields, client: client, context: context)
        case .refreshToken: issued = refresh(fields, client: client, context: context)
        case .clientCredentials: issued = clientCredentials(fields, client: client, context: context)
        }
        switch issued {
        case .failure(let error): return OAuthHTTP.error(error, basicAttempted: presented.usedBasic)
        case .success(let issue):
            if grant != .clientCredentials { recordUse(of: client, context: context) }
            return success(issue)
        }
    }

    /// Keep a client the owner's authorization is used by: it leaves the
    /// pending set and its inactivity period starts again.
    private static func recordUse(of client: OAuthClient, context: OAuthServerContext) {
        do {
            try context.clients.recordUse(id: client.clientID)
        } catch {
            DebugLog.persist("oauth", "the use of client \(client.clientID) could not be recorded: \(error)")
        }
    }

    /// Answer a revocation request: a known token withdraws what it belongs
    /// to, an unknown one is answered 200 all the same (RFC 7009 §2.2).
    static func revoke(_ request: HTTPRequest, context: OAuthServerContext) -> HTTPResponse {
        guard request.method == "POST" else { return OAuthHTTP.methodNotAllowed(["POST"]) }
        let fields: [String: String]
        let client: OAuthClient
        switch authenticate(request, context: context) {
        case .refused(let refusal): return refusal
        case .authenticated(let form, _, let authenticated): (fields, client) = (form, authenticated)
        }
        guard let token = fields["token"], !token.isEmpty else {
            return OAuthHTTP.error(OAuthError(.invalidRequest, "Missing token."))
        }
        switch context.grants.revoke(token: token, clientID: client.clientID) {
        case .revoked, .unknown:
            return HTTPResponse(status: 200, headers: OAuthHTTP.noStore)
        case .otherClient:
            return OAuthHTTP.error(OAuthError(.unauthorizedClient, "The token was issued to another client."))
        }
    }

    /// How reading and authenticating a request ended.
    private enum Authentication {
        case refused(HTTPResponse)
        case authenticated([String: String], OAuthClientAuthentication.Presented, OAuthClient)
    }

    /// The form, the presented credentials and the client they prove.
    private static func authenticate(_ request: HTTPRequest, context: OAuthServerContext) -> Authentication {
        let fields: [String: String]
        switch OAuthHTTP.formFields(of: request) {
        case .failure(let error): return .refused(OAuthHTTP.error(error))
        case .success(let decoded): fields = decoded
        }
        if OAuthHTTP.fieldWithControlCharacter(fields) != nil {
            return .refused(OAuthHTTP.error(OAuthError(.invalidRequest, "A parameter holds a control character.")))
        }
        let basicAttempted = request.headers["authorization"].map(OAuthClientAuthentication.isBasic) ?? false
        let presented: OAuthClientAuthentication.Presented
        switch OAuthClientAuthentication.presented(headers: request.headers, fields: fields) {
        case .failure(let error): return .refused(OAuthHTTP.error(error, basicAttempted: basicAttempted))
        case .success(let credentials): presented = credentials
        }
        switch OAuthClientAuthentication.authenticate(presented, clients: context.clients) {
        case .failure(let error): return .refused(OAuthHTTP.error(error, basicAttempted: presented.usedBasic))
        case .success(let client): return .authenticated(fields, presented, client)
        }
    }

    private static func exchangeCode(_ fields: [String: String], client: OAuthClient,
                                     context: OAuthServerContext) -> Result<TokenIssue, OAuthError> {
        guard let code = fields["code"], let redirectURI = fields["redirect_uri"],
              let verifier = fields["code_verifier"] else {
            return .failure(OAuthError(.invalidRequest, "code, redirect_uri and code_verifier are required."))
        }
        let resource: ResourceIdentifier?
        switch requestedResource(fields, context: context) {
        case .failure(let error): return .failure(error)
        case .success(let named): resource = named?.identifier
        }
        return context.grants.redeem(code: code, clientID: client.clientID, redirectURI: redirectURI,
                                     verifier: verifier, resource: resource)
    }

    private static func refresh(_ fields: [String: String], client: OAuthClient,
                                context: OAuthServerContext) -> Result<TokenIssue, OAuthError> {
        guard let token = fields["refresh_token"] else {
            return .failure(OAuthError(.invalidRequest, "Missing refresh_token."))
        }
        var scope: Set<String>?
        if let text = fields["scope"] {
            guard let parsed = OAuthScope.parse(text) else {
                return .failure(OAuthError(.invalidScope, "Malformed scope."))
            }
            scope = parsed
        }
        switch requestedResource(fields, context: context) {
        case .failure(let error): return .failure(error)
        case .success(let named):
            return context.grants.refresh(token: token, clientID: client.clientID, scope: scope,
                                          resource: named?.identifier)
        }
    }

    /// The client-credentials grant (RFC 6749 §4.4; MCP extension
    /// `io.modelcontextprotocol/oauth-client-credentials`): an access token
    /// bound to one resource and its scope, and no refresh token.
    private static func clientCredentials(_ fields: [String: String], client: OAuthClient,
                                          context: OAuthServerContext) -> Result<TokenIssue, OAuthError> {
        let resource: ProtectedResource
        switch requestedResource(fields, context: context) {
        case .failure(let error): return .failure(error)
        case .success(let named):
            guard let chosen = named ?? context.defaultResource(for: client.clientID),
                  context.issues(chosen, to: client.clientID) else {
                return .failure(OAuthError(.invalidTarget, "The resource is not served here, or not to this client."))
            }
            resource = chosen
        }
        if let text = fields["scope"] {
            guard let requested = OAuthScope.parse(text), requested == [resource.scope] else {
                return .failure(OAuthError(.invalidScope, "The only scope for this resource is \(resource.scope)."))
            }
        }
        return .success(context.grants.issueClientToken(
            clientID: client.clientID, scope: [resource.scope], resource: resource.identifier))
    }

    /// The resource a request names (RFC 8707), nil when it names none.
    private static func requestedResource(_ fields: [String: String],
                                          context: OAuthServerContext) -> Result<ProtectedResource?, OAuthError> {
        guard let text = fields["resource"] else { return .success(nil) }
        guard let resource = context.resource(named: text) else {
            return .failure(OAuthError(.invalidTarget, "The resource is not served here."))
        }
        return .success(resource)
    }

    private static func success(_ issue: TokenIssue) -> HTTPResponse {
        var body: [String: Any] = [
            "access_token": issue.accessToken,
            "token_type": tokenType,
            "expires_in": issue.expiresIn,
            "scope": OAuthScope.render(issue.scope),
        ]
        if let refresh = issue.refreshToken { body["refresh_token"] = refresh }
        return OAuthHTTP.json(200, body, headers: OAuthHTTP.noStore)
    }
}
