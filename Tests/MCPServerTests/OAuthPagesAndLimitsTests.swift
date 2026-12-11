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
// ABOUTME: Tests for the authorization pages and the OAuth rate limiter: escaping, CSP and its stylesheet hash, headers,
// ABOUTME: fixed windows per endpoint and address, IPv6 grouped by /64, and the bounded address table.

import CryptoKit
import XCTest
@testable import mirroir_mcp

final class OAuthPagesAndLimitsTests: XCTestCase {

    // MARK: - Pages

    func testEscapingCoversTextAndAttributes() {
        XCTAssertEqual(OAuthPages.escape("<a href=\"x\">'&'</a>"),
                       "&lt;a href=&quot;x&quot;&gt;&#39;&amp;&#39;&lt;/a&gt;")
        XCTAssertEqual(OAuthPages.escape("plain"), "plain")
    }

    func testTheCSPAllowsExactlyTheInlineStylesheet() throws {
        let page = OAuthPages.message(400, title: "T", text: "x")
        let csp = try XCTUnwrap(page.headers["Content-Security-Policy"])
        let hash = Data(SHA256.hash(data: Data(OAuthPageStyle.stylesheet.utf8))).base64EncodedString()
        XCTAssertTrue(csp.contains("style-src 'sha256-\(hash)'"), csp)
        XCTAssertTrue(String(decoding: page.body, as: UTF8.self)
            .contains("<style>\(OAuthPageStyle.stylesheet)</style>"))
        XCTAssertTrue(csp.contains("form-action 'none';"), "a page with no form posts nowhere")
        XCTAssertTrue(csp.contains("base-uri 'none'"))
    }

    func testTheStylesheetCarriesTheSiteTokensAndLoadsNothing() {
        let css = OAuthPageStyle.stylesheet
        // The colors of mirroir.dev's :root, website/src/styles/global.css.
        for token in ["--color-bg:#2e1f0f", "--color-text:#f5f0eb", "--color-muted:#c8b8a0",
                      "--color-border:#4a3828", "--color-code-bg:#241a0d", "--color-accent:#4da3ff",
                      "--color-brand:#4ade80", "--color-brand-hover:#6ee7a0", "--color-on-brand:#1a1008",
                      // The two notice colours global.css does not have, each AA on the card.
                      "--color-error:#ff8a7a", "--color-warning:#fbbf24"] {
            XCTAssertTrue(css.contains(token), token)
        }
        // The CSP is default-src 'none': nothing the stylesheet names could load.
        for loading in ["url(", "@import", "@font-face", "http"] {
            XCTAssertFalse(css.contains(loading), loading)
        }
    }

    func testEveryPageIsUncacheableAndUnframeableAndOnlyTheFormPostsToItsOwnOrigin() throws {
        let request = OAuthPages.Consent(try ApprovalDeskHarness.request())
        let pages = [OAuthPages.message(400, title: "T", text: "x"), OAuthPages.waiting(request),
                     OAuthPages.continuing()]
        for page in pages {
            XCTAssertEqual(page.headers, OAuthPages.headers)
        }
        let headers = OAuthPages.headers
        XCTAssertEqual(headers["Cache-Control"], "no-store")
        XCTAssertEqual(headers["X-Frame-Options"], "DENY")
        XCTAssertEqual(headers["X-Content-Type-Options"], "nosniff")
        XCTAssertEqual(headers["Referrer-Policy"], "no-referrer", "the address of a request's page names its request")
        XCTAssertTrue(headers["Content-Security-Policy"]?.contains("form-action 'none';") ?? false)

        for form in [OAuthPages.pending(request, triesLeft: 5), OAuthPages.pending(request, triesLeft: 1, wrongCode: true)] {
            var expected = headers
            expected["Content-Security-Policy"] = headers["Content-Security-Policy"]?
                .replacingOccurrences(of: "form-action 'none';", with: "form-action 'self';")
            expected["Referrer-Policy"] = "same-origin"
            XCTAssertEqual(form.headers, expected,
                           "the form posts to this origin only, and sends this origin as its Origin")
        }
    }

    func testThePageOfAWaitingRequestAsksForTheCodeAndShowsNone() throws {
        let request = OAuthPages.Consent(try ApprovalDeskHarness.request())
        let page = String(decoding: OAuthPages.pending(request, triesLeft: 5).body, as: UTF8.self)
        XCTAssertTrue(page.contains("<form method=\"post\"><label for=\"code\">Code</label> <input id=\"code\" "
            + "name=\"code\" required maxlength=\"32\" autocomplete=\"off\" autocapitalize=\"characters\" "
            + "autocorrect=\"off\" spellcheck=\"false\"><button type=\"submit\">Allow</button></form>"), page)
        XCTAssertTrue(page.contains("<p>On your Mac, <code>mirroir-mcp auth approve</code> lists this request with "
            + "a code. Type that code here to allow it.</p>"))
        XCTAssertTrue(page.contains("<p class=\"hint\">This request expires in 5 minutes.</p>"), page)
        XCTAssertFalse(page.contains("action="), "the form posts to its own address and names no handle")
        XCTAssertFalse(page.contains("http-equiv"), "the page does not reload over what is being typed")
        XCTAssertFalse(page.lowercased().contains("<script"))
        let wrong = OAuthPages.pending(request, triesLeft: 1, wrongCode: true)
        XCTAssertEqual(wrong.status, 400)
        XCTAssertTrue(String(decoding: wrong.body, as: UTF8.self).contains(
            "<p class=\"notice error\">That is not this request's code. 1 try left before the request is refused.</p>"))
    }

    func testEveryPageHasTheInlineLogoAndTheFooterAndLoadsNothing() throws {
        let request = OAuthPages.Consent(try ApprovalDeskHarness.request())
        let pages = [OAuthPages.message(400, title: "T", text: "x"), OAuthPages.waiting(request),
                     OAuthPages.continuing(), OAuthPages.pending(request, triesLeft: 5)]
        for page in pages {
            let html = String(decoding: page.body, as: UTF8.self)
            XCTAssertTrue(html.contains("<header class=\"brand\">\(OAuthPageStyle.logo)"), html)
            XCTAssertTrue(html.contains("<span class=\"wordmark\">mirroir</span>"))
            XCTAssertTrue(html.contains("<main class=\"card\">"))
            XCTAssertTrue(html.contains("<a href=\"https://async-io.live\">&copy; 2026 Async-IO</a>"))
            XCTAssertTrue(html.contains("<a href=\"https://async-io.live\">Support</a>"))
            // The CSP loads nothing and runs nothing: no image, no script, no inline style attribute.
            for absent in ["<img", "<script", "style=", "xlink", "http://"] {
                XCTAssertFalse(html.lowercased().contains(absent), absent)
            }
        }
        XCTAssertTrue(OAuthPageStyle.logo.hasPrefix("<svg class=\"logo\""))
        XCTAssertTrue(OAuthPageStyle.logo.hasSuffix("</svg>"))
    }

    func testTheLifetimeOfARequestIsSaidInTheSingularAndThePlural() {
        XCTAssertEqual(ApprovalPrompt.minutes(60), "1 minute")
        XCTAssertEqual(ApprovalPrompt.minutes(600), "10 minutes")
    }

    func testTheContinuingPageLoadsItsOwnAddressAgain() {
        let page = OAuthPages.continuing()
        XCTAssertEqual(page.status, 200)
        let html = String(decoding: page.body, as: UTF8.self)
        XCTAssertTrue(html.contains("<meta http-equiv=\"refresh\" content=\"0\">"), "no address: this page's own")
        XCTAssertFalse(html.contains("url="))
        XCTAssertFalse(html.lowercased().contains("<script") || html.contains("<form"))
    }

    func testAMessagePageEscapesItsTextAndKeepsExtraHeaders() {
        let page = OAuthPages.message(429, title: "<b>", text: "\"x\"", headers: ["Retry-After": "5"])
        XCTAssertEqual(page.status, 429)
        XCTAssertEqual(page.headers["Retry-After"], "5")
        let html = String(decoding: page.body, as: UTF8.self)
        XCTAssertTrue(html.contains("&lt;b&gt;") && html.contains("&quot;x&quot;"))
    }

    // MARK: - Rate limiter

    private final class Clock: @unchecked Sendable {
        var now: TimeInterval = 100
    }

    func testAWindowAllowsItsLimitThenNamesTheWait() {
        let clock = Clock()
        let limiter = OAuthRateLimiter(limits: [.token: 2], window: 60, now: { clock.now })
        let peer = PeerAddress(host: "198.51.100.1")
        XCTAssertEqual(limiter.admit(.token, from: peer), .allowed)
        XCTAssertEqual(limiter.admit(.token, from: peer), .allowed)
        clock.now += 15
        XCTAssertEqual(limiter.admit(.token, from: peer), .limited(retryAfter: 45))
        XCTAssertEqual(limiter.admit(.token, from: PeerAddress(host: "198.51.100.2")), .allowed, "per address")
        XCTAssertEqual(limiter.admit(.authorize, from: peer), .allowed, "an endpoint with no limit is open")
        clock.now += 45
        XCTAssertEqual(limiter.admit(.token, from: peer), .allowed, "a new window")
    }

    func testIPv6AddressesShareTheirSlash64() {
        let clock = Clock()
        let limiter = OAuthRateLimiter(limits: [.authorize: 1], window: 60, now: { clock.now })
        XCTAssertEqual(limiter.admit(.authorize, from: PeerAddress(host: "2001:db8:1:2::1")), .allowed)
        XCTAssertEqual(limiter.admit(.authorize, from: PeerAddress(host: "2001:db8:1:2:ffff::9")),
                       .limited(retryAfter: 60))
        XCTAssertEqual(limiter.admit(.authorize, from: PeerAddress(host: "2001:db8:1:3::1")), .allowed)
    }

    func testAddressKeys() {
        XCTAssertEqual(OAuthRateLimiter.addressKey("192.0.2.4"), "192.0.2.4")
        XCTAssertEqual(OAuthRateLimiter.addressKey("::ffff:192.0.2.4"), "192.0.2.4", "IPv4-mapped is IPv4")
        XCTAssertEqual(OAuthRateLimiter.addressKey("fe80::1%en0"), "fe80000000000000::/64")
        XCTAssertEqual(OAuthRateLimiter.addressKey("2001:db8::1"), "20010db800000000::/64")
        XCTAssertEqual(OAuthRateLimiter.addressKey("not-an-ip"), "not-an-ip")
    }

    func testTheAddressTableStaysBounded() {
        let clock = Clock()
        let limiter = OAuthRateLimiter(limits: [.token: 1], window: 60, maxAddresses: 3, now: { clock.now })
        for index in 0..<4 {
            clock.now += 1
            XCTAssertEqual(limiter.admit(.token, from: PeerAddress(host: "203.0.113.\(index)")), .allowed)
        }
        XCTAssertEqual(limiter.admit(.token, from: PeerAddress(host: "203.0.113.0")), .allowed,
                       "the oldest window was dropped to stay within the cap")
        XCTAssertEqual(limiter.admit(.token, from: PeerAddress(host: "203.0.113.3")), .limited(retryAfter: 60))
    }
}
