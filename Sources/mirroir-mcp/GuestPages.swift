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
// ABOUTME: What a guest sees: the invitation, the code, the picture, and why there is none. They name neither owner nor phone.
// ABOUTME: Every page but the one with the picture runs no script, as the authorization pages whose look they share.

import Foundation

enum GuestPages {

    private static let invited = "You were invited to watch an iPhone"
    /// Characters the code field takes: six digits, and the space they are read with.
    private static let codeMaxLength = GuestCode.length + 1

    /// The first page of every link, good or not. Its form goes to its own
    /// address; nothing is asked of the owner before it is sent.
    static var start: HTTPResponse {
        page(200, invited, """
            <p>You will need a code from the person who sent you this link. Continue when you can call them.</p>\
            <form method="post"><button type="submit">Continue</button></form>\
            <p class="hint">Continue in the browser you will watch in. The link lets one browser in. \
            If this browser was already let in, Continue takes you back.</p>
            """, hasForm: true)
    }

    /// The browser waits: its mark, and the field for the code the owner reads out.
    static func code(mark: String, wrongCode: Bool) -> HTTPResponse {
        let wrong = wrongCode
            ? "<p class=\"notice error\" id=\"wrong\" role=\"alert\">That code is not right. Tell them your mark again, "
                + "and type the code they read to you.</p>"
            : ""
        let described = wrongCode ? "aria-invalid=\"true\" aria-describedby=\"wrong seen\"" : "aria-describedby=\"seen\""
        let field = OAuthPages.codeField
        return page(wrongCode ? 400 : 200, invited, """
            \(wrong)<p>Call the person who sent you this link, and tell them this mark:</p>\
            <p class="mark"><code>\(OAuthPages.escape(mark))</code></p>\
            <form method="post"><label for="\(field)">Six-digit code they read to you</label>\
            <input class="digits" id="\(field)" name="\(field)" inputmode="numeric" autocomplete="off" \
            maxlength="\(codeMaxLength)" pattern="[0-9]{3} ?[0-9]{3}" title="Six digits" required \(described)>\
            <button type="submit">Watch</button></form>\
            <p class="hint" id="seen">The code works in this browser only. They will see when you connect, for how long, \
            your browser and your address.</p>
            """, hasForm: true)
    }

    static var linkDoesNotWork: HTTPResponse {
        page(404, "This link does not work", """
            <p>It may be too old, already used, or cancelled.</p>\
            <p class="about">If you joined in another browser, go back to that one. \
            Otherwise ask the person who sent it for a new link.</p>
            """)
    }

    static var tooManyWrongCodes: HTTPResponse {
        page(403, "Too many wrong codes", """
            <p>This link no longer works.</p>\
            <p class="about">Ask the person who sent it for a new link.</p>
            """)
    }

    static var twoBrowsers: HTTPResponse {
        page(403, "This link was opened in two browsers", """
            <p>Neither was let in, and the link no longer works.</p>\
            <p class="about">Call the person who sent it, tell them, and ask for a new link. Open it in one browser only.</p>
            """)
    }

    static var ownerBrowser: HTTPResponse {
        page(403, "This browser is signed in as the owner", """
            <p>A link for a guest does not open here. It was not used.</p>\
            <p class="about">To see what your guest sees, open it in a private window.</p>\
            <form action="\(OwnerPagePath.sharing)"><button type="submit">Go to sharing</button></form>\
            <p class="hint">The link lets one browser in. If you join with it yourself, your guest needs a new one.</p>
            """, hasForm: true)
    }

    static var ended: HTTPResponse {
        page(403, "Sharing has ended", """
            <p>You can no longer watch this iPhone.</p>\
            <p class="about">To watch again, ask the person who invited you for a new link.</p>
            """)
    }

    static var notThisBrowser: HTTPResponse {
        page(403, "This browser cannot watch now", """
            <p>If you joined in another browser, go back to that one.</p>\
            <p class="about">Otherwise ask the person who invited you for a new link.</p>
            """)
    }

    static var liveViewOff: HTTPResponse {
        page(503, "The live view is off", """
            <p>The iPhone cannot be watched now. Sharing has not ended, so you do not need a new link.</p>\
            \(watchForm("Try again"))<p class="hint">If it stays off, tell the person who invited you.</p>
            """, hasForm: true)
    }

    static var noPlace: HTTPResponse {
        page(503, "You cannot watch at the moment", """
            <p>Sharing has not ended, and you do not need a new link. Wait a few minutes, then try again.</p>\
            \(watchForm("Try again"))<p class="hint">If it goes on, tell the person who invited you.</p>
            """, hasForm: true)
    }

    /// Another window of the same browser took over. It does not come back by
    /// itself, or two windows would push each other out for ever.
    static var tookOver: HTTPResponse {
        page(200, "Another connection took over", """
            <p>Only one at a time is allowed, so this one was closed.</p>\(watchForm("Watch here"))\
            <p class="hint">Watching here closes the other one. If it was not you, tell the person who invited you.</p>
            """, hasForm: true)
    }

    /// Another site opened this window: only a press here opens the picture.
    static var openedElsewhere: HTTPResponse {
        page(200, "Watch the iPhone here?", """
            <p>Another page opened this one.</p>\(watchForm("Watch here"))\
            <p class="hint">If you already watch in another window, that one will close.</p>
            """, hasForm: true)
    }

    static func tooManyRequests(retryAfter: Int) -> HTTPResponse {
        var response = page(429, "Too many requests", "<p>Wait a minute, then load this page again.</p>")
        response.headers["Retry-After"] = String(retryAfter)
        return response
    }

    /// Not a window's own navigation, or a form another page sent.
    static var notFromHere: HTTPResponse {
        page(403, "This page did not open", """
            <p>Open your link again in a window of an up-to-date browser.</p>
            """)
    }

    /// The page with the picture. Its script and style are files of this Mac;
    /// it connects to `authority` and nowhere else.
    static func watching(authority: String) -> HTTPResponse {
        let body = """
            <!DOCTYPE html><html lang="en"><head><meta charset="utf-8">\
            <meta name="viewport" content="width=device-width,initial-scale=1"><title>Watching an iPhone</title>\
            <style>\(SharingPageStyle.stylesheet)</style><link rel="stylesheet" href="\(GuestAssets.stylesheet)">\
            <script type="module" src="\(GuestAssets.script)"></script></head><body class="guest">\
            <header class="guest-bar"><span class="brand">\(OAuthPageStyle.logo)<span class="wordmark">mirroir</span></span>\
            <span class="status wait" id="status" role="status">Connecting</span></header><main class="guest-main">\
            <canvas class="picture" id="screen" width="300" height="650" role="img" aria-label="The iPhone's screen"></canvas>\
            <div class="guest-side"><div id="watching"><h1>You can watch</h1><p class="about">You cannot tap or type.</p>\
            <dl class="facts"><dt>Time left</dt><dd id="left">&nbsp;</dd></dl>\
            <p class="hint">The person who invited you sees when you connect, for how long, your browser and your address. \
            Opening it in another window closes it here.</p>\
            <p class="hint">To stop watching, close this page. To come back, open your link again in this browser.</p></div>\
            <div id="stopped" hidden><h1>The picture stopped</h1>\
            <p class="about">This page lost the connection and keeps trying.</p>\
            <p class="hint">If sharing has not ended, you do not need a new link.</p></div>\
            <noscript><p class="notice error">This page needs JavaScript to show the picture.</p></noscript></div></main>\
            </body></html>
            """
        var headers = SharingPageStyle.headers(hasForm: false)
        headers["Content-Security-Policy"] = "default-src 'none'; script-src 'self'; "
            + "style-src 'self' \(SharingPageStyle.hashSource); connect-src 'self' wss://\(authority); "
            + "form-action 'none'; frame-ancestors 'none'; base-uri 'none'"
        return HTTPResponse(status: 200, headers: headers, body: Data(body.utf8))
    }

    private static func watchForm(_ button: String) -> String {
        "<form action=\"\(GuestPath.watch)\"><button type=\"submit\">\(button)</button></form>"
    }

    private static func page(_ status: Int, _ title: String, _ body: String, hasForm: Bool = false) -> HTTPResponse {
        SharingPageStyle.page(status, title, body, hasForm: hasForm)
    }
}

/// The files of the page with the picture. The three that draw it are the
/// viewer's own; none that sends input or signs in is among them.
enum GuestAssets {
    static let script = GuestPath.watch + "/guest.js"
    static let stylesheet = GuestPath.watch + "/guest.css"

    static let files: [String: ViewerAsset] = [
        script: ViewerAsset(contentType: ViewerAssets.javascript, bytes: PackageResources.guest_js),
        stylesheet: ViewerAsset(contentType: ViewerAssets.css, bytes: PackageResources.guest_css),
        GuestPath.watch + "/painter.js": ViewerAsset(contentType: ViewerAssets.javascript, bytes: PackageResources.painter_js),
        GuestPath.watch + "/rfb-session.js":
            ViewerAsset(contentType: ViewerAssets.javascript, bytes: PackageResources.rfb_session_js),
        GuestPath.watch + "/rfb-wire.js":
            ViewerAsset(contentType: ViewerAssets.javascript, bytes: PackageResources.rfb_wire_js),
    ]
}
