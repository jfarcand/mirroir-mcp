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
// ABOUTME: /oauth/authorize/pending: the page of one stored request, for the browser that opened it. GET shows it or its
// ABOUTME: answer; POST takes the code `auth approve` shows on the Mac, from that browser only, and approves the request.

import Foundation
import HelperLib

/// The page a stored authorization request waits on. It asks for the code
/// the owner's terminal shows beside the request; once the browser that
/// opened the request sends that code while the owner still waits, the
/// request is approved, and the page's next load confirms the client,
/// issues the authorization code and sends the browser back. A request
/// dropped before that is answered as refused. The address alone opens
/// nothing: the browser must send the cookie it was given when the request
/// was stored, and any other is told what a request that never existed is told.
enum OAuthApprovalEndpoint {

    /// The query member that names the request.
    static let handleParameter = "request"

    /// Where the page of the request `handle` names is.
    static func location(of handle: String) -> String {
        "\(OAuthMetadata.approvalPath)?\(handleParameter)=\(URLFormCodec.encode(handle))"
    }

    static func respond(to request: HTTPRequest, context: OAuthServerContext) -> HTTPResponse {
        switch request.method {
        case "GET": return show(request, context: context)
        case "POST": return submit(request, context: context)
        default: return OAuthHTTP.methodNotAllowed(["GET", "POST"])
        }
    }

    private static func handle(of request: HTTPRequest) -> String {
        (try? URLFormCodec.decode(request.query))?[handleParameter] ?? ""
    }

    private static func show(_ request: HTTPRequest, context: OAuthServerContext) -> HTTPResponse {
        guard let browser = ApprovalCookie.value(in: request) else { return gone }
        switch context.approvals.outcome(handle: handle(of: request), browser: browser) {
        case .pending(let approved, let triesLeft):
            return OAuthPages.pending(OAuthPages.Consent(approved), triesLeft: triesLeft)
        case .approved(let approved):
            return issue(approved, context: context)
        case .refused(let approved) where approved.verified:
            return OAuthAuthorizeEndpoint.redirect(
                to: approved.redirectURI, status: 303,
                error: OAuthError(.accessDenied, "The request was refused or dropped on the Mac."),
                state: approved.state, issuer: context.issuer)
        case .refused:
            return OAuthPages.message(200, title: "Denied", text: "The application was not given access. "
                + "Go back to the application and start again.")
        case .gone:
            return gone
        }
    }

    /// A code typed on the page. Only the browser that opened the request is
    /// heard: one that sends no cookie or another one is told the request
    /// does not exist, and nothing is counted. A cookie set `SameSite=Lax`
    /// is not sent with a form another site posts here, and an `Origin`
    /// that is not this server's own is refused before the code is read.
    private static func submit(_ request: HTTPRequest, context: OAuthServerContext) -> HTTPResponse {
        if let origin = request.headers["origin"], origin != context.issuer {
            return OAuthPages.message(403, title: "Forbidden", text: "This form may be sent from its own page only.")
        }
        guard let browser = ApprovalCookie.value(in: request) else { return gone }
        guard case .success(let fields) = OAuthHTTP.formFields(of: request) else {
            return OAuthPages.message(400, title: "Invalid request", text: "Send the code from the request's page.")
        }
        let typed = fields[OAuthPages.codeField] ?? ""
        switch context.approvals.submit(handle: handle(of: request), browser: browser, typed: typed) {
        case .answered:
            return OAuthPages.continuing()
        case .wrongCode(let approved, let triesLeft):
            return OAuthPages.pending(OAuthPages.Consent(approved), triesLeft: triesLeft, wrongCode: true)
        case .gone:
            return gone
        }
    }

    /// What a request that is not there is told, and a browser that did not open it.
    private static var gone: HTTPResponse {
        OAuthPages.message(
            404, title: "Request not found",
            text: "This request has expired, was already answered, or was opened in another browser. "
                + "Go back to the application and start again.")
    }

    /// The owner approved: confirm a client whose id is a URL, then send the
    /// browser back with an authorization code.
    private static func issue(_ approved: OAuthAuthorizeEndpoint.Approved, context: OAuthServerContext) -> HTTPResponse {
        if approved.verified, context.clients.client(id: approved.client.clientID) == nil {
            return OAuthPages.message(400, title: "Unknown application",
                                      text: "This application is not registered with this Mac.")
        }
        if let page = MetadataDocumentClients.confirm(approved, context: context) { return page }
        if approved.client.isPending { recordApproval(of: approved.client, context: context) }
        let grantID = OAuthGrantStore.newGrantID()
        do { try context.access.set(AppAccess(rules: approved.rules), for: grantID) } catch {
            // A grant with no entry may only look.
            DebugLog.persist("oauth", "the owner's choice for \(approved.client.clientID) could not be saved: \(error)")
        }
        let code = context.grants.issueCode(
            clientID: approved.client.clientID, redirectURI: approved.redirectURI,
            codeChallenge: approved.codeChallenge, scope: approved.scope,
            resource: approved.resource.identifier, grantID: grantID)
        var parameters = [("code", code)]
        if let state = approved.state { parameters.append(("state", state)) }
        parameters.append(("iss", context.issuer))
        return OAuthAuthorizeEndpoint.seeOther(
            OAuthAuthorizeEndpoint.appending(parameters, to: approved.redirectURI), status: 303)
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
}
