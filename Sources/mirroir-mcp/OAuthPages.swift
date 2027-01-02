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
// ABOUTME: The HTML the authorize endpoint shows: wait on the Mac, type the Mac's code, continuing, and the error page.
// ABOUTME: Logo, card, Async-IO footer; no script; one form, posted to its own page; values escaped; never framed.

import CryptoKit
import Foundation
import HelperLib

/// The authorization pages. They run no script. The page of a waiting
/// request has one form, which sends the code `auth approve` shows on the
/// Mac back to that same page; no page ever shows a code. The one
/// stylesheet, `OAuthPageStyle.stylesheet`, is inline and allowed by its hash.
enum OAuthPages {

    /// What a page shows of an authorization request.
    struct Consent: Equatable, Sendable {
        let clientName: String
        let clientID: String
        /// The host the browser goes back to, which the owner must recognise.
        let redirectHost: String
        let resource: String
        let scope: String
        /// Every redirect the client registered is on the machine its browser
        /// runs on: a local app, not a web service, will receive the authorization.
        let loopbackOnly: Bool
        /// The owner gave the client its name, or it ships with the server.
        let nameIsVerified: Bool

        /// What the client supplied is shown as the Mac's terminal shows it:
        /// without the characters that hide or reorder text, and cut.
        init(_ request: OAuthAuthorizeEndpoint.Approved) {
            let shown = { TerminalText.clean($0, max: TimingConstants.oauthApprovalMaxFieldCharacters) }
            clientName = shown(request.client.name)
            clientID = shown(request.client.clientID)
            redirectHost = shown(request.redirectHost)
            resource = request.resource.identifier.canonical
            scope = OAuthScope.render(request.scope)
            loopbackOnly = request.loopbackOnly
            nameIsVerified = request.nameIsVerified
        }
    }

    /// The command the owner runs on the Mac.
    static let approveCommand = "mirroir-mcp \(AuthCommand.commandName) \(AuthCommand.approveVerb)"

    /// The company behind mirroir, where the footer's two links go.
    static let asyncIO = "https://async-io.live"

    /// The name of the form field that carries the code.
    static let codeField = "code"

    /// Characters the code field takes: the code, its hyphen and spaces a person may add.
    static let codeFieldMaxLength = 32

    /// `'sha256-…'`, the CSP source that allows exactly `OAuthPageStyle.stylesheet`.
    static var stylesheetHashSource: String { hashSource(of: OAuthPageStyle.stylesheet) }

    /// The CSP source that allows exactly `stylesheet`, inline in a page.
    static func hashSource(of stylesheet: String) -> String {
        "'sha256-" + Data(SHA256.hash(data: Data(stylesheet.utf8))).base64EncodedString() + "'"
    }

    /// The request waits for its code. The form has no `action`, so it posts
    /// to this page's own address, and the page holds no handle. It does not
    /// reload by itself: that would wipe what is being typed.
    ///
    /// - Parameters:
    ///   - triesLeft: Wrong codes left before the request is refused.
    ///   - wrongCode: A code was just sent that is not this request's. What
    ///     was typed is never shown back.
    static func pending(_ page: Consent, triesLeft: Int, wrongCode: Bool = false) -> HTTPResponse {
        let warning = page.loopbackOnly
            ? "<p class=\"notice warning\">This application receives the authorization on the computer it runs on. "
                + "Approve only if you started it yourself.</p>"
            : ""
        let wrong = wrongCode
            ? "<p class=\"notice error\">That is not this request's code. \(triesLeft) "
                + "\(triesLeft == 1 ? "try" : "tries") left before the request is refused.</p>"
            : ""
        let lifetime = ApprovalPrompt.minutes(TimingConstants.oauthApprovalLifetimeSeconds)
        let body = """
            <h1>Allow access to this Mac's iPhone?</h1>\(rows(page))\(warning)\(wrong)\
            <p>On your Mac, open the mirroir menu or run <code>\(escape(approveCommand))</code>: it shows this request \
            with a code. Type that code here to allow it.</p>\
            <form method="post"><label for="\(codeField)">Code</label> \
            <input id="\(codeField)" name="\(codeField)" required maxlength="\(codeFieldMaxLength)" \
            autocomplete="off" autocapitalize="characters" autocorrect="off" spellcheck="false">\
            <button type="submit">Allow</button></form>\
            <p class="hint">This request expires in \(lifetime).</p>
            """
        return html(wrongCode ? 400 : 200, title: "Authorize mirroir", body: body, headers: formHeaders)
    }

    /// The request has its answer: load this page's own address again, which
    /// sends the browser on. The answer is not sent from here because a
    /// browser applies the form's `form-action 'self'` to every redirect
    /// that follows a form; a refresh is a navigation of its own.
    static func continuing() -> HTTPResponse {
        html(200, title: "Continuing", body: "<h1>Continuing</h1><p>This page goes on to the application.</p>",
             headers: headers, head: "<meta http-equiv=\"refresh\" content=\"0\">")
    }

    /// A page that only says what happened, for a request that cannot be
    /// sent back to its client.
    static func message(_ status: Int, title: String, text: String, headers: [String: String] = [:]) -> HTTPResponse {
        var response = html(status, title: title, body: "<h1>\(escape(title))</h1><p>\(escape(text))</p>",
                            headers: Self.headers)
        response.headers.merge(headers) { _, given in given }
        return response
    }

    /// The security headers every page without a form carries.
    static var headers: [String: String] {
        [
            "Content-Type": "text/html; charset=utf-8",
            "Content-Security-Policy": "default-src 'none'; style-src \(stylesheetHashSource); "
                + "form-action 'none'; frame-ancestors 'none'; base-uri 'none'",
            "Cache-Control": "no-store",
            "Pragma": "no-cache",
            "X-Frame-Options": "DENY",
            "X-Content-Type-Options": "nosniff",
            // The address of a request's page names its request: it is sent
            // to no other page, the application's included.
            "Referrer-Policy": "no-referrer",
        ]
    }

    /// The headers of the page with the form: it may post to this origin
    /// only. Its referrer policy is `same-origin` because a browser sends
    /// `Origin: null` with a form posted from a `no-referrer` page, and the
    /// endpoint checks that `Origin` is this server's own; the address
    /// still goes to no other origin.
    static var formHeaders: [String: String] {
        var form = headers
        form["Content-Security-Policy"] = "default-src 'none'; style-src \(stylesheetHashSource); "
            + "form-action 'self'; frame-ancestors 'none'; base-uri 'none'"
        form["Referrer-Policy"] = "same-origin"
        return form
    }

    /// `text` safe inside HTML text and double-quoted attributes.
    static func escape(_ text: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": escaped += "&amp;"
            case "<": escaped += "&lt;"
            case ">": escaped += "&gt;"
            case "\"": escaped += "&quot;"
            case "'": escaped += "&#39;"
            default: escaped.append(character)
            }
        }
        return escaped
    }

    /// The request's rows. The host the browser goes back to comes first and
    /// stands out: it is what the owner can check. A name the client chose
    /// for itself is shown as its claim.
    private static func rows(_ page: Consent) -> String {
        let name = page.nameIsVerified ? page.clientName : "claims to be \"\(page.clientName)\" (not verified)"
        let rows = [
            ("Application", name),
            ("Client ID", page.clientID),
            ("Access to", page.resource),
            ("Scope", page.scope),
        ].map { "<dt>\(escape($0.0))</dt><dd>\(escape($0.1))</dd>" }.joined()
        return "<dl><dt>Returns to</dt><dd><strong>\(escape(page.redirectHost))</strong></dd>\(rows)</dl>"
    }

    /// The page around `body`: the logo and wordmark above the card that holds it, the
    /// footer below. `head` goes into the head after the charset. The policy in `headers`
    /// allows `stylesheet`.
    static func html(_ status: Int, title: String, body: String, headers: [String: String],
                     head: String = "", stylesheet: String = OAuthPageStyle.stylesheet) -> HTTPResponse {
        let document = """
            <!DOCTYPE html><html lang="en"><head><meta charset="utf-8">\(head)\
            <meta name="viewport" content="width=device-width,initial-scale=1">\
            <title>\(escape(title))</title><style>\(stylesheet)</style></head><body>\
            <div class="shell"><header class="brand">\(OAuthPageStyle.logo)\
            <span class="wordmark">mirroir</span></header>\
            <main class="card">\(body)</main>\
            <footer class="site-footer"><a href="\(asyncIO)">&copy; 2026 Async-IO</a>\
            <span aria-hidden="true"> &middot; </span><a href="\(asyncIO)">Support</a></footer></div></body></html>
            """
        return HTTPResponse(status: status, headers: headers, body: Data(document.utf8))
    }
}
