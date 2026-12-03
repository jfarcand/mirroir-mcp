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
// ABOUTME: The HTML the authorize endpoint shows: the owner's consent form and the error page, with no JavaScript at all.
// ABOUTME: Every reflected value is escaped; every page is uncacheable, unframeable and locked down by its own CSP.

import CryptoKit
import Foundation

/// The authorization pages. They run no script; the one stylesheet is inline
/// and allowed by its hash. `form-action` lists the page's own origin and the
/// validated redirect origin, because browsers apply it to the redirect a
/// form POST is answered with.
enum OAuthPages {

    /// What the consent page shows and carries.
    struct Consent: Equatable, Sendable {
        let clientName: String
        let clientID: String
        /// The host the browser goes back to, which the owner must recognise.
        let redirectHost: String
        let resource: String
        let scope: String
        /// Every redirect the client registered is on this machine: a local
        /// app, not a web service, will receive the authorization.
        let loopbackOnly: Bool
        /// The authorization request, carried through the POST.
        let hiddenFields: [String: String]
        let ownerFields: [OwnerFormField]
        /// A sentence above the form, such as a refused key.
        let notice: String?
        /// The validated redirect URI's origin, allowed as a form action.
        let redirectOrigin: String
    }

    /// The form field naming the owner's choice.
    static let actionField = "action"
    static let approveAction = "approve"
    static let denyAction = "deny"

    /// The page's whole stylesheet.
    static let stylesheet = """
        body{font-family:-apple-system,system-ui,sans-serif;max-width:32rem;margin:2rem auto;padding:0 1rem;\
        color:#1d1d1f}h1{font-size:1.4rem}dl{display:grid;grid-template-columns:auto 1fr;gap:.3rem 1rem}\
        dt{color:#6e6e73}dd{margin:0;word-break:break-all}.warn,.notice{padding:.6rem;border-radius:6px}\
        .warn{background:#fff4ce}.notice{background:#fde2e1}label{display:block;margin-top:1rem}\
        input{width:100%;font-size:1rem;padding:.4rem;box-sizing:border-box}\
        button{margin-top:1rem;margin-right:.5rem;font-size:1rem;padding:.4rem 1rem}
        """

    /// `'sha256-…'`, the CSP source that allows exactly `stylesheet`.
    static var stylesheetHashSource: String {
        "'sha256-" + Data(SHA256.hash(data: Data(stylesheet.utf8))).base64EncodedString() + "'"
    }

    /// The consent form.
    static func consent(_ page: Consent, status: Int = 200) -> HTTPResponse {
        var rows = [
            ("Application", page.clientName),
            ("Client ID", page.clientID),
            ("Returns to", page.redirectHost),
            ("Access to", page.resource),
            ("Scope", page.scope),
        ].map { "<dt>\(escape($0.0))</dt><dd>\(escape($0.1))</dd>" }.joined()
        rows = "<dl>\(rows)</dl>"
        let warning = page.loopbackOnly
            ? "<p class=\"warn\">This application receives the authorization on the computer it runs on. "
                + "Approve only if you started it yourself.</p>"
            : ""
        let notice = page.notice.map { "<p class=\"notice\">\(escape($0))</p>" } ?? ""
        let hidden = page.hiddenFields.keys.sorted().map { name in
            "<input type=\"hidden\" name=\"\(escape(name))\" value=\"\(escape(page.hiddenFields[name] ?? ""))\">"
        }.joined()
        let owner = page.ownerFields.map { field in
            "<label>\(escape(field.label))<input type=\"password\" name=\"\(escape(field.name))\" "
                + "autocomplete=\"\(escape(field.autocomplete))\"></label>"
        }.joined()
        let body = """
            <h1>Allow access to this Mac's iPhone?</h1>\(notice)\(rows)\(warning)\
            <form method="post" action="\(OAuthMetadata.authorizePath)">\(hidden)\(owner)\
            <button type="submit" name="\(actionField)" value="\(approveAction)">Approve</button>\
            <button type="submit" name="\(actionField)" value="\(denyAction)">Deny</button></form>
            """
        return html(status, title: "Authorize mirroir", body: body, formAction: page.redirectOrigin)
    }

    /// A page that only says what happened, for a request that cannot be
    /// sent back to its client.
    static func message(_ status: Int, title: String, text: String, headers: [String: String] = [:]) -> HTTPResponse {
        var response = html(status, title: title, body: "<h1>\(escape(title))</h1><p>\(escape(text))</p>",
                            formAction: nil)
        response.headers.merge(headers) { _, given in given }
        return response
    }

    /// The security headers every page carries.
    static func headers(formAction: String?) -> [String: String] {
        let actions = ["'self'", formAction].compactMap { $0 }.joined(separator: " ")
        return [
            "Content-Type": "text/html; charset=utf-8",
            "Content-Security-Policy": "default-src 'none'; style-src \(stylesheetHashSource); "
                + "form-action \(actions); frame-ancestors 'none'; base-uri 'none'",
            "Cache-Control": "no-store",
            "Pragma": "no-cache",
            "X-Frame-Options": "DENY",
            "X-Content-Type-Options": "nosniff",
            // Not `no-referrer`: with it a browser sends `Origin: null` on the
            // form POST, and the endpoint requires the real origin there.
            "Referrer-Policy": "same-origin",
        ]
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

    private static func html(_ status: Int, title: String, body: String, formAction: String?) -> HTTPResponse {
        let document = """
            <!DOCTYPE html><html lang="en"><head><meta charset="utf-8">\
            <meta name="viewport" content="width=device-width,initial-scale=1">\
            <title>\(escape(title))</title><style>\(stylesheet)</style></head><body>\(body)</body></html>
            """
        return HTTPResponse(status: status, headers: headers(formAction: formAction), body: Data(document.utf8))
    }
}
