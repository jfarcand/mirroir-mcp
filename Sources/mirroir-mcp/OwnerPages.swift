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
// ABOUTME: The owner's pages around their content: the sign-in cards, the bar and the footer, the stylesheet and its policy.
// ABOUTME: They load nothing and run no script. Every name, label and address is escaped where it is written.

import Foundation
import HelperLib

enum OwnerPages {

    /// The sheet the pages were drawn with: relay.mirroir.dev's, with what sharing adds.
    static let stylesheet = String(decoding: PackageResources.owner_css, as: UTF8.self)
    private static let hashSource = OAuthPages.hashSource(of: stylesheet)

    static func escape(_ text: String) -> String { OAuthPages.escape(text) }

    // MARK: - A browser that is not signed in

    static let signIn = card(200, title: "Sign in", """
        <h1>Sharing on this Mac</h1>\
        <p class="about">For the owner of this Mac. To sign this browser in, you need a code from the Mac. It then opens this \
        page from anywhere while the Mac is connected. The sign-in lapses after \(unusedDays) days without use, or \
        \(mostDays) days in all, and you need a new code.</p>\(form(.signIn, button: "Sign in"))\
        <p class="hint">Do not sign in on the iPhone you share: people who watch it would see this page.</p>\
        <h2>Not at your Mac?</h2>\
        <ul class="ways"><li>Use another browser that is still signed in here.</li>\
        <li>If you can reach the Mac over SSH, get the code there: <code class="cmd">\(OAuthPages.approveCommand)</code></li>\
        <li>To cut everyone, open this Mac&rsquo;s page on your relay and press Revoke. That is for good: every app must be \
        set up again.</li></ul>
        """)

    /// The browser waits for its code. `address` is what its address bar must show.
    static func code(address: String, wrongCode: Bool) -> HTTPResponse {
        let wrong = wrongCode ? """
            <p class="notice error" id="err" role="alert">That is not the code your Mac shows for this browser. Check it and \
            type it again.</p>
            """ : ""
        let field = """
            <label for="k">Code shown on your Mac</label><input id="k" name="\(OAuthPages.codeField)" \
            maxlength="\(OAuthPages.codeFieldMaxLength)" autocomplete="off" autocapitalize="characters" spellcheck="false" \
            required \(wrongCode ? "aria-invalid=\"true\" aria-describedby=\"err chk\"" : "aria-describedby=\"chk\"")>
            """
        return card(wrongCode ? 400 : 200, title: wrongCode ? "Wrong code" : "Type the code", """
            <h1>Sign this browser in</h1>\(wrong)\
            <p>Open mirroir in your Mac&rsquo;s menu bar. It shows a code marked &ldquo;Sign a browser in as you&rdquo;. In a \
            terminal, use <code class="cmd">\(OAuthPages.approveCommand)</code>.</p>\
            \(form(.code, button: "Sign in", before: field, spaced: true))\
            <p class="hint" id="chk">Before you type it, check that your browser&rsquo;s address bar and your Mac both show \
            <code>\(escape(address))</code></p>\
            <p class="hint">The sign-in lapses after \(unusedDays) days without use, or \(mostDays) days in all.</p>
            """)
    }

    static let requestOver = card(200, title: "Request over", """
        <h1>This request is over</h1>\
        <p>Its code works no more. This browser is not signed in.</p>\
        \(form(.signIn, button: "Start again"))<p class="hint">Your Mac will show a new code.</p>
        """)

    static let signInNotSaved = card(500, title: "Not signed in", """
        <h1>This browser is not signed in</h1>\
        <p>The code was right, but this Mac could not save the sign-in. Make sure <code>~/.mirroir-mcp/sharing</code> can be \
        written on the Mac, then start again.</p>\(form(.signIn, button: "Start again"))
        """)

    /// Reached only past a sign-out that is neither written nor removed from the file.
    static let signOutNotSaved = card(500, title: "Signed out, not saved", """
        <h1>Signed out, but not saved</h1>\
        <p>This browser is signed out while mirroir runs. After a restart, its sign-in could work again. On your Mac, make \
        sure <code>~/.mirroir-mcp/sharing</code> can be written, then run \
        <code class="cmd">mirroir-mcp auth revoke --all</code>.</p>
        """)

    /// An action from a page of an earlier sign-in, or from a browser whose sign-in lapsed.
    static let nothingChanged = card(403, title: "Nothing was changed", """
        <h1>Nothing was changed</h1>\
        <p>That page was from a sign-in that is over, so what you pressed was not done.</p>\
        <p class="about">Open sharing again, sign in if it asks, then press it there.</p>\
        <p><a class="button" href="\(OwnerPagePath.sharing)">Open sharing</a></p>
        """)

    static let notFromHere = card(403, title: "This page did not open", """
        <h1>This page did not open</h1>\
        <p>Another site sent this request, or your browser is too old to say. Nothing was changed.</p>\
        <p><a class="button" href="\(OwnerPagePath.sharing)">Open sharing</a></p>
        """)

    static func tooManyRequests(retryAfter: Int) -> HTTPResponse {
        var response = card(429, title: "Too many requests", """
            <h1>Too many requests</h1><p>Wait a few minutes, then load this page again.</p>\
            <p class="about">You can also end sharing on the Mac: open mirroir in its menu bar.</p>
            """)
        response.headers["Retry-After"] = String(retryAfter)
        return response
    }

    // MARK: - The frame

    private static let signOutMeans = "To come back, this browser needs a new code from your Mac."

    private static let unusedDays = TimingConstants.sharingSignInUnusedSeconds / 86_400
    private static let mostDays = TimingConstants.sharingSignInMaxSeconds / 86_400

    private static var headers: [String: String] { SharingPageStyle.headers(hasForm: true, hashSource: hashSource) }

    private static func card(_ status: Int, title: String, _ body: String) -> HTTPResponse {
        OAuthPages.html(status, title: title + " - mirroir sharing", body: body, headers: headers, stylesheet: stylesheet)
    }

    /// A form that asks for `action`. `before` is markup.
    static func form(_ action: OwnerForm, session: OwnerSession? = nil, view: String? = nil, button: String,
                     style: String = "", label: String? = nil, before: String = "", spaced: Bool = false) -> String {
        let fields = action.fields(session: session, view: view).map {
            "<input type=\"hidden\" name=\"\($0.0)\" value=\"\(escape($0.1))\">"
        }.joined()
        let press = "<button type=\"submit\"" + (style.isEmpty ? "" : " class=\"\(style)\"")
            + (label.map { " aria-label=\"\(escape($0))\"" } ?? "") + ">\(escape(button))</button>"
        return "<form method=\"post\" action=\"\(OwnerPagePath.sharing)\">" + fields + before
            + (spaced ? "<div class=\"gap\">\(press)</div>" : press) + "</form>"
    }

    /// A page of a signed-in browser. `title` is text; `back` and `body` are markup.
    static func console(title: String, back: String, body: String, _ context: OwnerPageContext) -> HTTPResponse {
        let document = """
            <!DOCTYPE html><html lang="en"><head><meta charset="utf-8">\
            <meta name="viewport" content="width=device-width,initial-scale=1"><title>\(escape(title))</title>\
            <style>\(stylesheet)</style></head><body class="admin\(context.holdsButtons ? " just-opened" : "")">\
            <header class="admin-bar"><div class="admin-top"><a class="brand" href="\(OwnerPagePath.sharing)">\
            \(OAuthPageStyle.logo)<span class="wordmark">mirroir <span class="product">sharing</span></span></a>\
            <div class="who"><span>\(escape(context.mac.name))</span>\
            \(context.button(.signOut, "Sign out", style: "secondary small", what: signOutMeans))</div></div></header>\
            <main class="admin-main">\(back)\(body)</main><div class="admin-foot"><footer class="site-footer">\
            <a href="\(OAuthPages.asyncIO)">&copy; 2026 Async-IO</a><span aria-hidden="true"> &middot; </span>\
            <a href="\(OAuthPages.asyncIO)">Support</a></footer></div></body></html>
            """
        return HTTPResponse(status: 200, headers: headers, body: Data(document.utf8))
    }
}
