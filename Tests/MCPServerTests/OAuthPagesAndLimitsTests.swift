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
        let hash = Data(SHA256.hash(data: Data(OAuthPages.stylesheet.utf8))).base64EncodedString()
        XCTAssertTrue(csp.contains("style-src 'sha256-\(hash)'"), csp)
        XCTAssertTrue(String(decoding: page.body, as: UTF8.self).contains("<style>\(OAuthPages.stylesheet)</style>"))
        XCTAssertTrue(csp.contains("form-action 'self';"), "a message page posts nowhere else")
        XCTAssertTrue(csp.contains("base-uri 'none'"))
    }

    func testEveryPageIsUncacheableUnframeableAndKeepsItsOriginOnPost() {
        let headers = OAuthPages.headers(formAction: "https://app.example.com")
        XCTAssertEqual(headers["Cache-Control"], "no-store")
        XCTAssertEqual(headers["X-Frame-Options"], "DENY")
        XCTAssertEqual(headers["X-Content-Type-Options"], "nosniff")
        XCTAssertEqual(headers["Referrer-Policy"], "same-origin",
                       "no-referrer would make the browser send Origin: null on the form POST")
        XCTAssertTrue(headers["Content-Security-Policy"]?.contains("form-action 'self' https://app.example.com;")
                      ?? false)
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
