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
// ABOUTME: Tests the link and the code as a browser meets them: what loads, what a form does, and who is turned away.
// ABOUTME: Above all that loading a link, however often and by whoever, asks nothing of the owner and spends nothing.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class GuestShareRoutesTests: XCTestCase {

    private typealias Browser = GuestRoutesHarness.Browser
    private var harness: GuestRoutesHarness!

    override func setUpWithError() throws { harness = try GuestRoutesHarness() }
    override func tearDown() { harness.remove() }

    private func heading(_ response: HTTPResponse) -> String { GuestRoutesHarness.heading(response) }

    func testLoadingALinkAsksNothingAndSpendsNothing() throws {
        let priya = try harness.share("Priya")
        var pages = Set<Data>()
        for index in 0..<50 {
            let scanner = Browser(agent: "LinkPreview/\(index)", address: "198.51.100.\(index)")
            for link in [priya.link, "/share?t=unknown", "/share"] {
                let page = harness.send("GET", link, .load, scanner, changing: ["sec-fetch-mode": nil, "sec-fetch-dest": nil,
                                                                                 "sec-fetch-site": nil])
                XCTAssertEqual(page.status, 200)
                XCTAssertEqual(page.cookies, [])
                pages.insert(page.body)
            }
            XCTAssertEqual(harness.send("HEAD", priya.link, .load, scanner).status, 405)
        }
        XCTAssertEqual(pages.count, 1, "a good link and an unknown one show the same page")
        XCTAssertNil(harness.engine.desk.waiting(for: priya.id))
        var browser = Browser()
        try harness.letIn(&browser, to: priya)
    }

    func testAGuestIsLetInWithTheCodeAndTheSpentLinkLeadsBack() throws {
        let priya = try harness.share("Priya")
        var browser = Browser()
        let asked = harness.send("POST", priya.link, .form, browser)
        XCTAssertEqual(asked.status, 303)
        XCTAssertEqual(asked.headers["Location"], GuestPath.code)
        browser.keep(asked)
        let waiting = try XCTUnwrap(harness.engine.desk.waiting(for: priya.id))
        XCTAssertEqual(waiting.browser, "Safari on iPhone")
        XCTAssertEqual(waiting.address, browser.address)
        let owner = try harness.code(of: priya.id)
        let page = harness.send("GET", GuestPath.code, .load, browser)
        XCTAssertEqual(page.status, 200)
        XCTAssertFalse(GuestRoutesHarness.text(page).contains(owner.code), "the code is never on the guest's page")
        XCTAssertFalse(GuestRoutesHarness.text(page).contains("Priya"))

        let wrong = harness.send("POST", GuestPath.code, .form, browser, form: ["code": "000 000"])
        XCTAssertEqual(wrong.status, 400)
        XCTAssertTrue(GuestRoutesHarness.text(wrong).contains("That code is not right"))
        let right = harness.send("POST", GuestPath.code, .form, browser, form: ["code": GuestCode.display(owner.code)])
        owner.close()
        XCTAssertEqual(right.headers["Location"], GuestPath.watch)
        for cookie in right.cookies {
            for attribute in ["__Host-", "Secure", "HttpOnly", "SameSite=Strict"] { XCTAssertTrue(cookie.contains(attribute)) }
        }
        browser.keep(right)
        XCTAssertEqual(browser.cookies.keys.sorted(), [SharingCookies.guest.name])
        XCTAssertEqual(heading(harness.send("GET", GuestPath.watch, .load, browser)), "You can watch")

        XCTAssertEqual(harness.send("POST", priya.link, .form, browser).headers["Location"], GuestPath.watch)
        XCTAssertEqual(harness.send("GET", GuestPath.code, .load, browser).headers["Location"], GuestPath.watch,
                       "going back leads to the picture")
        XCTAssertEqual(heading(harness.send("POST", priya.link, .form, Browser())), "This link does not work")
    }

    func testANewLinkOpenedInTheBrowserThatIsInIsNotSpent() throws {
        let priya = try harness.share("Priya")
        var browser = Browser()
        try harness.letIn(&browser, to: priya)
        let second = try harness.engine.newLink(for: priya.id)
        let link = GuestPath.link(token: second.token)
        XCTAssertEqual(harness.send("POST", link, .form, browser).headers["Location"], GuestPath.watch)
        XCTAssertNil(harness.engine.desk.waiting(for: priya.id))
        var other = Browser(address: "198.51.100.7")
        try harness.letIn(&other, to: (priya.id, link))
        XCTAssertEqual(heading(harness.send("GET", GuestPath.watch, .load, browser)), "This browser cannot watch now")
    }

    func testAfterTheEndTheLinkLeadsToTheEnd() throws {
        let priya = try harness.share("Priya")
        var browser = Browser()
        try harness.letIn(&browser, to: priya)
        _ = harness.engine.end(priya.id, from: .mac)
        XCTAssertEqual(harness.send("POST", priya.link, .form, browser).headers["Location"], GuestPath.watch)
        XCTAssertEqual(heading(harness.send("GET", GuestPath.watch, .load, browser)), "Sharing has ended")
        XCTAssertEqual(heading(harness.send("POST", priya.link, .form, Browser())), "This link does not work")
        XCTAssertEqual(heading(harness.send("GET", GuestPath.watch, .load)), "This browser cannot watch now")
    }

    func testTheOwnersBrowserIsTurnedAwayAndTheLinkStaysGood() throws {
        let priya = try harness.share("Priya")
        XCTAssertTrue(harness.signIn.browser.ask(waiting: "w", label: "Safari on Mac", address: "192.0.2.8"))
        let window = harness.signIn.desk.open()
        let code = try XCTUnwrap(harness.signIn.desk.shown(in: window).first).code
        guard case .signedIn(let cookie) = harness.signIn.browser.submit(waiting: "w", typed: code) else {
            return XCTFail("signed in")
        }
        let owner = Browser(cookies: [SharingCookies.owner.name: cookie])
        XCTAssertEqual(heading(harness.send("POST", priya.link, .form, owner)), "This browser is signed in as the owner")
        XCTAssertNil(harness.engine.desk.waiting(for: priya.id))
        XCTAssertEqual(harness.reports.values, [], "nor does it count as a guest")
        var browser = Browser()
        try harness.letIn(&browser, to: priya)
    }

    func testTwoBrowsersCancelTheLinkAndBothAreTold() throws {
        let priya = try harness.share("Priya")
        var (one, two) = (Browser(), Browser(address: "198.51.100.7"))
        one.keep(harness.send("POST", priya.link, .form, one))
        two.keep(harness.send("POST", priya.link, .form, two))
        for browser in [one, two] {
            XCTAssertEqual(heading(harness.send("GET", GuestPath.code, .load, browser)), "This link was opened in two browsers")
        }
        XCTAssertEqual(heading(harness.send("POST", priya.link, .form, Browser())), "This link does not work")
    }

    func testFiveWrongCodesCancelTheLinkAndNothingTypedCountsForNothing() throws {
        let priya = try harness.share("Priya")
        var browser = Browser()
        browser.keep(harness.send("POST", priya.link, .form, browser))
        let owner = try harness.code(of: priya.id)
        defer { owner.close() }
        for _ in 0..<10 {
            XCTAssertEqual(harness.send("POST", GuestPath.code, .form, browser).headers["Location"], GuestPath.code)
        }
        for _ in 1..<TimingConstants.sharingMaxWrongCodes {
            XCTAssertEqual(harness.send("POST", GuestPath.code, .form, browser, form: ["code": "1"]).status, 400)
        }
        XCTAssertEqual(harness.send("POST", GuestPath.code, .form, browser, form: ["code": "1"]).status, 303)
        XCTAssertEqual(heading(harness.send("GET", GuestPath.code, .load, browser)), "Too many wrong codes")
        XCTAssertEqual(harness.send("POST", GuestPath.code, .form, browser, form: ["code": owner.code]).status, 303)
        XCTAssertEqual(heading(harness.send("GET", GuestPath.watch, .load, browser)), "This browser cannot watch now")
    }

    func testAFormOfAnotherPageDoesNothing() throws {
        let priya = try harness.share("Priya")
        var browser = Browser()
        browser.keep(harness.send("POST", priya.link, .form, browser))
        let owner = try harness.code(of: priya.id)
        defer { owner.close() }
        let forged: [[String: String?]] = [
            ["origin": nil], ["origin": "null"], ["origin": "https://other.example.com"],
            ["sec-fetch-site": "same-site"], ["sec-fetch-site": "cross-site"], ["sec-fetch-site": nil],
            ["sec-fetch-mode": "cors"], ["sec-fetch-dest": "iframe"],
        ]
        for changes in forged {
            XCTAssertEqual(harness.send("POST", GuestPath.code, .form, browser, form: ["code": owner.code],
                                        changing: changes).status, 403, "\(changes)")
            XCTAssertEqual(harness.send("POST", priya.link, .form, Browser(), changing: changes).status, 403, "\(changes)")
        }
        XCTAssertNotNil(harness.engine.desk.waiting(for: priya.id), "the link was not opened in a second browser")
        XCTAssertEqual(harness.send("POST", GuestPath.code, .form, browser, form: ["code": owner.code]).headers["Location"],
                       GuestPath.watch)
    }

    func testAGuestUsesUpNoneOfWhatTheOwnersAppsHave() throws {
        let guest = Browser(address: "192.0.2.10")
        for _ in 0..<(TimingConstants.sharingPagesPerWindow) { _ = harness.send("GET", "/share", .load, guest) }
        let limited = harness.send("GET", "/share", .load, guest)
        XCTAssertEqual(limited.status, 429)
        XCTAssertNotNil(limited.headers["Retry-After"])
        XCTAssertEqual(harness.send("GET", "/share", .load, Browser(address: "192.0.2.11")).status, 200)
        XCTAssertNotEqual(harness.send("POST", OAuthMetadata.tokenPath, .form, guest).status, 429)
        XCTAssertNotEqual(harness.send("GET", OAuthMetadata.authorizePath, .load, guest).status, 429)
    }

    func testEveryPageHasItsPolicyAndRunsNoScript() throws {
        let pages = [GuestPages.start, GuestPages.code(mark: "R7", wrongCode: true), GuestPages.linkDoesNotWork,
                     GuestPages.tooManyWrongCodes, GuestPages.twoBrowsers, GuestPages.ownerBrowser, GuestPages.ended,
                     GuestPages.notThisBrowser, GuestPages.liveViewOff, GuestPages.noPlace, GuestPages.tookOver,
                     GuestPages.tooManyRequests(retryAfter: 1), GuestPages.notFromHere]
        for page in pages {
            let policy = try XCTUnwrap(page.headers["Content-Security-Policy"])
            XCTAssertTrue(policy.hasPrefix("default-src 'none'; style-src 'sha256-"), policy)
            XCTAssertFalse(policy.contains("script-src"))
            XCTAssertTrue(policy.contains("frame-ancestors 'none'"))
            XCTAssertTrue(policy.contains(OAuthPages.hashSource(of: SharingPageStyle.stylesheet)))
            XCTAssertTrue(GuestRoutesHarness.text(page).contains("<style>\(SharingPageStyle.stylesheet)</style>"))
            XCTAssertEqual(page.headers["Cache-Control"], "no-store")
            XCTAssertFalse(GuestRoutesHarness.text(page).contains("<script"))
            XCTAssertEqual(GuestRoutesHarness.text(page).contains("<form"), policy.contains("form-action 'self'"))
        }
    }

    func testABrowserIsNamedFromListsOnly() {
        let named = [
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Version/18.7 Safari/605.1.15": "Safari on Mac",
            "Mozilla/5.0 (Windows NT 10.0) AppleWebKit/537.36 Chrome/140.0 Safari/537.36 Edg/140.0": "Edge on Windows",
            "Mozilla/5.0 (Linux; Android 16) AppleWebKit/537.36 Chrome/140.0 Mobile Safari/537.36": "Chrome on Android",
            "Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0": "Firefox on Linux",
            "<b>Owner</b>": BrowserLabel.unknown,
        ]
        for (agent, name) in named { XCTAssertEqual(BrowserLabel.describe(agent), name) }
        XCTAssertEqual(BrowserLabel.describe(nil), BrowserLabel.unknown)
    }
}
