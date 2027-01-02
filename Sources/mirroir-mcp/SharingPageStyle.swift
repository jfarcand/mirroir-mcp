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
// ABOUTME: The look of the sharing pages, the guest's and the owner's: the authorization pages' stylesheet in the relay's colours.
// ABOUTME: A guest's address and the owner's Sharing link are on the relay, whose own pages have these colours.

/// The stylesheet of the sharing pages, and the page and policy around it.
enum SharingPageStyle {

    /// `OAuthPageStyle.stylesheet`, then the colours of relay.mirroir.dev in place of mirroir.dev's.
    static let stylesheet = OAuthPageStyle.stylesheet + """
        :root{--color-bg:#1e1a16;--color-text:#f2eee9;--color-muted:#b0a597;--color-border:#36302a;\
        --color-code-bg:#15120f;--color-accent:#4ade80}html{background:#16130f}
        """

    static let hashSource = OAuthPages.hashSource(of: stylesheet)

    /// The security headers of a page; one that `hasForm` may post it to this Mac.
    static func headers(hasForm: Bool, hashSource: String = hashSource) -> [String: String] {
        var headers = hasForm ? OAuthPages.formHeaders : OAuthPages.headers
        headers["Content-Security-Policy"] = "default-src 'none'; style-src \(hashSource); "
            + "form-action \(hasForm ? "'self'" : "'none'"); frame-ancestors 'none'; base-uri 'none'"
        // A page that opened this one in a window cannot steer it afterwards.
        headers["Cross-Origin-Opener-Policy"] = "same-origin"
        return headers
    }

    /// A page with `title` as its heading. `body` is markup.
    static func page(_ status: Int, _ title: String, _ body: String, hasForm: Bool = false) -> HTTPResponse {
        OAuthPages.html(status, title: title, body: "<h1>\(title)</h1>" + body, headers: headers(hasForm: hasForm),
                        stylesheet: stylesheet)
    }
}
