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
// ABOUTME: Tests who gets the picture at /watch: the cookie that opens it, and every request that must not.
// ABOUTME: A page of another Mac of the same relay is the same site for a browser, so each bad Origin has a test of its own.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class GuestWatchRoutesTests: XCTestCase {

    private typealias Browser = GuestRoutesHarness.Browser
    private var harness: GuestRoutesHarness!

    override func setUpWithError() throws { harness = try GuestRoutesHarness() }
    override func tearDown() { harness.remove() }

    private func heading(_ response: HTTPResponse) -> String { GuestRoutesHarness.heading(response) }

    private func letIn(_ name: String) throws -> (id: ShareID, browser: Browser) {
        let share = try harness.share(name)
        var browser = Browser()
        try harness.letIn(&browser, to: share)
        return (share.id, browser)
    }

    private func state(_ browser: Browser, page: String? = nil) throws -> [String: Any] {
        let reply = harness.send("GET", GuestPath.state + (page.map { "?page=" + $0 } ?? ""), .fetch, browser)
        XCTAssertEqual(reply.status, 200)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: reply.body) as? [String: Any])
    }

    private func socket(_ browser: Browser, changing changes: [String: String?] = [:]) -> Int {
        harness.send("GET", GuestPath.socket, .socket, browser, changing: changes).status
    }

    // MARK: - Origin

    /// A refused socket leaves the guest's own session alone and costs the share nothing.
    private func assertRefused(_ changes: [String: String?], line: UInt = #line) throws {
        let (_, browser) = try letIn("Priya")
        let watching = try harness.watch(browser)
        harness.reports.removeAll()
        for _ in 0..<(TimingConstants.sharingSocketsPerWindow * 2) {
            XCTAssertEqual(socket(browser, changing: changes), 403, line: line)
        }
        XCTAssertFalse(watching.isClosed, line: line)
        XCTAssertEqual(harness.reports.values, [], line: line)
        XCTAssertEqual(socket(browser), 101, "none of those was counted", line: line)
    }

    func testASocketWithoutAnOriginIsRefusedBeforeItCounts() throws { try assertRefused(["origin": nil]) }

    func testASocketWithANullOriginIsRefusedBeforeItCounts() throws { try assertRefused(["origin": "null"]) }

    func testASocketFromAnotherMacsPageIsRefusedBeforeItCounts() throws {
        try assertRefused(["origin": "https://other.example.com"])
    }

    func testASocketFromAnOriginThatOnlyLooksLikeThisOneIsRefused() throws {
        let (_, browser) = try letIn("Priya")
        for origin in ["http://phone.example.com", "https://phone.example.com:8443", "https://phone.example.com.evil.example",
                       "https://PHONE.example.com", "https://phone.example.com/", "https://phone.example.com, null", ""] {
            XCTAssertEqual(socket(browser, changing: ["origin": origin]), 403, origin)
        }
        XCTAssertEqual(socket(browser, changing: ["sec-fetch-site": "same-site"]), 403)
        XCTAssertEqual(socket(browser, changing: ["sec-fetch-site": "same-origin"]), 101)
    }

    // MARK: - Who

    func testTheAdmissionCookieAloneOpensTheSocket() throws {
        let (_, browser) = try letIn("Priya")
        let value = try XCTUnwrap(browser.cookies[SharingCookies.guest.name])
        XCTAssertEqual(socket(browser), 101)
        XCTAssertEqual(socket(Browser()), 403)
        for name in [SharingCookies.owner.name, SharingCookies.guestAsking.name, ApprovalCookie.name] {
            XCTAssertEqual(socket(Browser(cookies: [name: value])), 403, name)
            XCTAssertEqual(heading(harness.send("GET", GuestPath.watch, .load, Browser(cookies: [name: value]))),
                           "This browser cannot watch now", name)
            XCTAssertEqual(try state(Browser(cookies: [name: value]))["state"] as? String, "unknown", name)
        }
        for bearer in ["Bearer \(value)", "Bearer \(try accessToken())"] {
            XCTAssertEqual(socket(Browser(), changing: ["authorization": bearer]), 403)
        }
        XCTAssertEqual(socket(Browser(), changing: [
            "sec-websocket-protocol": "\(ViewerUpgradeCheck.protocolName), \(ViewerUpgradeCheck.tokenPrefix)\(value)"]), 403)
        XCTAssertEqual(socket(browser, changing: ["host": "evil.example"]), 421)
    }

    private func accessToken() throws -> String {
        let issued = try OAuthTestServer.json(harness.fixture.exchange(try harness.fixture.code()))
        return try XCTUnwrap(issued["access_token"] as? String)
    }

    func testTheAdmissionCookieOpensNothingOfTheOwners() throws {
        let (_, browser) = try letIn("Priya")
        XCTAssertEqual(harness.send("POST", "/mcp", .fetch, browser).status, 401)
        for path in ["/rfb", "/viewer/"] {
            XCTAssertEqual(harness.send("GET", path, .load, browser).status, 404, path)
        }
        let stranger = harness.send("GET", OwnerPagePath.sharing, .load, Browser())
        let value = try XCTUnwrap(browser.cookies[SharingCookies.guest.name])
        for name in [SharingCookies.guest.name, SharingCookies.owner.name, SharingCookies.ownerAsking.name] {
            let answer = harness.send("GET", OwnerPagePath.sharing, .load, Browser(cookies: [name: value]))
            XCTAssertEqual(answer, stranger, name)
        }
    }

    func testEndClosesThePictureAndTheStateSaysWhy() throws {
        let (id, browser) = try letIn("Priya")
        let watching = try harness.watch(browser)
        XCTAssertEqual(try state(browser)["state"] as? String, "live")
        _ = harness.engine.end(id, from: .mac)
        XCTAssertTrue(watching.wasCut)
        XCTAssertEqual(try state(browser)["state"] as? String, "ended")
        XCTAssertNil(try state(browser)["secondsLeft"])
        XCTAssertEqual(socket(browser), 403)
        XCTAssertEqual(heading(harness.send("GET", GuestPath.watch, .load, browser)), "Sharing has ended")
    }

    func testOneBrowserInTwoSharesKeepsTheLastAndEndingOneLeavesTheOther() throws {
        let priya = try harness.share("Priya")
        let robin = try harness.share("Robin")
        var browser = Browser()
        try harness.letIn(&browser, to: priya)
        let first = browser
        try harness.letIn(&browser, to: robin)
        let (one, two) = (try harness.watch(first), try harness.watch(browser))
        _ = harness.engine.end(priya.id, from: .mac)
        XCTAssertTrue(one.wasCut)
        XCTAssertFalse(two.isClosed)
        XCTAssertEqual(try state(first)["state"] as? String, "ended")
        XCTAssertEqual(try state(browser)["state"] as? String, "live")
    }

    // MARK: - What the page is told

    func testAWindowThatComesBackSeesThatAnotherOneWatches() throws {
        let (_, browser) = try letIn("Priya")
        let (mine, other) = (HostCookie.freshValue(), HostCookie.freshValue())
        XCTAssertEqual(try state(browser, page: mine)["elsewhere"] as? Bool, false)
        let first = try harness.watch(browser, page: mine)
        XCTAssertEqual(try state(browser, page: mine)["elsewhere"] as? Bool, false)
        let second = try harness.watch(browser, page: other)
        XCTAssertTrue(waitUntil { first.isClosed })
        XCTAssertTrue(first.wasCut)
        XCTAssertEqual(try state(browser, page: mine)["elsewhere"] as? Bool, true)
        XCTAssertEqual(try state(browser, page: other)["elsewhere"] as? Bool, false)
        XCTAssertEqual(try state(browser)["elsewhere"] as? Bool, true)
        XCTAssertFalse(second.isClosed)
        XCTAssertEqual(heading(harness.send("GET", GuestPath.watch + "?stopped=elsewhere", .load, browser)),
                       "Another connection took over")
        XCTAssertEqual(heading(harness.send("GET", GuestPath.watch + "?stopped=elsewhere", .load)),
                       "This browser cannot watch now", "the address alone says nothing")
    }

    func testThePageSaysHowMuchTimeIsLeftAndNothingOfTheOwner() throws {
        let (_, browser) = try letIn("Priya")
        let reply = try state(browser)
        XCTAssertEqual(Set(reply.keys), ["state", "secondsLeft", "elsewhere"])
        XCTAssertEqual(try XCTUnwrap(reply["secondsLeft"] as? Int), 3_600, accuracy: 5)
        let page = harness.send("GET", GuestPath.watch, .load, browser)
        XCTAssertFalse(GuestRoutesHarness.text(page).contains("Priya"))
        let policy = try XCTUnwrap(page.headers["Content-Security-Policy"])
        XCTAssertTrue(policy.contains("script-src 'self';"))
        XCTAssertTrue(policy.contains("connect-src 'self' wss://phone.example.com;"))
        XCTAssertFalse(policy.contains("unsafe"))
    }

    /// Another Mac of the same relay is the same site to a browser: a window it opens carries the cookie.
    func testAnotherSiteCannotOpenThePictureByItself() throws {
        let (_, browser) = try letIn("Priya")
        let watching = try harness.watch(browser)
        for site in ["same-site", "cross-site", nil] {
            let page = harness.send("GET", GuestPath.watch, .load, browser, changing: ["sec-fetch-site": site])
            XCTAssertEqual(heading(page), "Watch the iPhone here?")
            XCTAssertFalse(GuestRoutesHarness.text(page).contains("<script"))
        }
        XCTAssertFalse(watching.isClosed)
        for site in ["none", "same-origin"] {
            let page = harness.send("GET", GuestPath.watch, .load, browser, changing: ["sec-fetch-site": site])
            XCTAssertTrue(GuestRoutesHarness.text(page).contains("<script"))
            XCTAssertEqual(page.headers["Cross-Origin-Opener-Policy"], "same-origin", "who opened it cannot steer it")
        }
    }

    func testOnlyThisMacsPageAsksTheStateAndOnlyAWindowLoadsThePage() throws {
        let (_, browser) = try letIn("Priya")
        for site in ["same-site", "cross-site", "none", nil] {
            XCTAssertEqual(harness.send("GET", GuestPath.state, .fetch, browser, changing: ["sec-fetch-site": site]).status, 403)
        }
        XCTAssertEqual(harness.send("GET", GuestPath.watch, .fetch, browser).status, 403)
        XCTAssertEqual(harness.send("GET", GuestPath.watch, .load, browser, changing: ["sec-fetch-dest": "iframe"]).status, 403)
        XCTAssertEqual(harness.send("GET", GuestPath.watch, .load, browser, changing: ["sec-fetch-mode": nil]).status, 403)
    }

    func testAGuestsRequestsAreReportedSoThatARelayKeepsTheirConnection() throws {
        let (_, browser) = try letIn("Priya")
        harness.reports.removeAll()
        _ = harness.send("GET", GuestPath.watch, .load, browser)
        _ = harness.send("GET", GuestPath.state, .fetch, browser)
        _ = socket(browser)
        XCTAssertEqual(harness.reports.values.count, 3)
        _ = harness.send("GET", GuestPath.watch, .load)
        _ = harness.send("GET", GuestPath.watch, .fetch, browser)
        _ = harness.send("GET", "/share", .load, browser)
        XCTAssertEqual(harness.reports.values.count, 3)
    }

    func testTheCountsAreOfTheShareWhateverTheAddress() throws {
        let (_, browser) = try letIn("Priya")
        let (_, robin) = try letIn("Robin")
        for _ in 0..<TimingConstants.sharingSocketsPerWindow { XCTAssertEqual(socket(browser), 101) }
        var moved = browser
        moved.address = "203.0.113.5"
        XCTAssertEqual(socket(moved), 429)
        XCTAssertEqual(socket(robin), 101)
        for _ in 0..<TimingConstants.sharingStatesPerWindow { _ = harness.send("GET", GuestPath.state, .fetch, browser) }
        XCTAssertEqual(harness.send("GET", GuestPath.state, .fetch, moved).status, 429)
        XCTAssertEqual(harness.send("GET", GuestPath.state, .fetch, robin).status, 200)
    }

    func testWithoutAPictureOrAPlaceTheShareIsStillOn() throws {
        harness.remove()
        harness = try GuestRoutesHarness(hasPicture: false)
        let (_, browser) = try letIn("Priya")
        XCTAssertEqual(heading(harness.send("GET", GuestPath.watch, .load, browser)), "The live view is off")
        XCTAssertEqual(try state(browser)["state"] as? String, "off")
        XCTAssertEqual(socket(browser), 503)
        harness.remove()
        harness = try GuestRoutesHarness(maxClients: 2)
        let (_, first) = try letIn("Priya")
        let (_, second) = try letIn("Robin")
        let watching = try harness.watch(first)
        XCTAssertEqual(heading(harness.send("GET", GuestPath.watch, .load, second)), "You cannot watch at the moment")
        XCTAssertEqual(try state(second)["state"] as? String, "full")
        XCTAssertEqual(try state(first)["state"] as? String, "live", "one's own place is always there")
        XCTAssertFalse(watching.isClosed)
    }
}
