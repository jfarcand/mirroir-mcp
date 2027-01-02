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
// ABOUTME: Tests of the owner's page through the public router: signing in, and which requests may end a share.
// ABOUTME: Requests are built as a browser sends them; a test takes one header, cookie or field away.

import HelperLib
import XCTest
@testable import mirroir_mcp

final class OwnerRoutesTests: XCTestCase {

    private typealias Browser = GuestRoutesHarness.Browser
    private static let path = OwnerPagePath.sharing
    private var harness: GuestRoutesHarness!
    private let connections = StandInConnections()

    override func setUpWithError() throws {
        harness = try GuestRoutesHarness()
        harness.engine.watch(connections)
    }

    override func tearDown() {
        harness.remove()
        harness = nil
    }

    private func text(_ response: HTTPResponse) -> String { GuestRoutesHarness.text(response) }

    private func open(_ query: String = "", _ browser: Browser = Browser(), changing changes: [String: String?] = [:]) -> HTTPResponse {
        harness.send("GET", Self.path + query, .load, browser, changing: changes)
    }

    private func post(_ form: [String: String], _ browser: Browser, changing changes: [String: String?] = [:]) -> HTTPResponse {
        harness.send("POST", Self.path, .form, browser, form: form, changing: changes)
    }

    /// Press Sign in, and type the code the Mac shows.
    private func signIn(_ browser: inout Browser) throws {
        browser.keep(post(["action": "sign-in"], browser))
        let window = harness.signIn.desk.open()
        defer { harness.signIn.desk.close(window) }
        let code = try XCTUnwrap(harness.signIn.desk.shown(in: window).last).code
        let answer = post(["action": "code", "code": code], browser)
        XCTAssertEqual(answer.status, 303)
        browser.keep(answer)
        XCTAssertNotNil(browser.cookies[SharingCookies.owner.name])
    }

    private func signedIn() throws -> Browser {
        var browser = Browser(agent: "Mozilla/5.0 (Macintosh) Chrome/140 Safari/537", address: "192.0.2.8")
        try signIn(&browser)
        return browser
    }

    /// The fields of the form on `page` whose button or label has `words`, as a browser would send them.
    private func fields(_ words: String, on page: HTTPResponse) throws -> [String: String] {
        let form = try XCTUnwrap(text(page).components(separatedBy: "<form").dropFirst()
            .map { $0.components(separatedBy: "</form>")[0] }.first { $0.contains(words) })
        var fields: [String: String] = [:]
        for input in form.components(separatedBy: "<input type=\"hidden\" ").dropFirst() {
            let parts = input.components(separatedBy: "\"")
            fields[parts[1]] = parts[3]
        }
        return fields
    }

    private func isLive(_ share: ShareID) -> Bool { harness.engine.registry.share(share) != nil }

    /// Follow the answer to a form, without its fragment.
    private func follow(_ answer: HTTPResponse, _ browser: Browser) throws -> HTTPResponse {
        XCTAssertEqual(answer.status, 303)
        let target = try XCTUnwrap(answer.headers["Location"]).components(separatedBy: "#")[0]
        return harness.send("GET", target, .load, browser, changing: ["sec-fetch-site": "same-origin"])
    }

    // MARK: - Signing in

    func testABrowserSignsInWithTheCodeOfTheMacAndStaysSignedIn() throws {
        var browser = Browser(agent: "Mozilla/5.0 (Macintosh) Chrome/140 Safari/537")
        XCTAssertTrue(text(open()).contains("Sharing on this Mac"))
        let asked = post(["action": "sign-in"], browser)
        XCTAssertEqual(asked.headers["Location"], Self.path)
        browser.keep(asked)
        XCTAssertTrue(text(open("", browser)).contains("\(GuestRoutesHarness.origin)\(Self.path)"), "the address to compare is shown")
        XCTAssertEqual(harness.signIn.desk.waiting().map(\.browser), ["Chrome on Mac"])

        let window = harness.signIn.desk.open()
        let code = try XCTUnwrap(harness.signIn.desk.shown(in: window).first).code
        let wrong = post(["action": "code", "code": code == "BBBBBBBB" ? "CCCCCCCC" : "BBBBBBBB"], browser)
        XCTAssertEqual(wrong.status, 400)
        XCTAssertTrue(text(wrong).contains("That is not the code"))
        XCTAssertEqual(wrong.cookies, [])

        let answer = post(["action": "code", "code": code], browser)
        XCTAssertTrue(answer.cookies.contains { $0.hasPrefix(SharingCookies.owner.name) && $0.contains("SameSite=Lax") && $0.contains("HttpOnly") })
        browser.keep(answer)
        XCTAssertNil(browser.cookies[SharingCookies.ownerAsking.name], "the waiting cookie is gone")
        XCTAssertTrue(text(open("", browser)).contains("You are not sharing this iPhone"))
    }

    func testARequestTheMacRefusedSaysSoAndCanStartAgain() throws {
        var browser = Browser()
        browser.keep(post(["action": "sign-in"], browser))
        XCTAssertTrue(harness.signIn.refuse(try XCTUnwrap(harness.signIn.desk.waiting().first).id))
        XCTAssertTrue(text(open("", browser)).contains("This request is over"))
        browser.keep(post(["action": "sign-in"], browser))
        XCTAssertTrue(text(open("", browser)).contains("Code shown on your Mac"))
    }

    func testABrowserThatIsNotSignedInLearnsNothing() throws {
        let before = open()
        let share = try harness.share("Robin")
        var guest = Browser()
        try harness.letIn(&guest, to: share)
        var strange = Browser()
        strange.cookies = [SharingCookies.owner.name: HostCookie.freshValue()]
        for browser in [Browser(), guest, strange] {
            for query in ["", "?share=\(share.id)", "?view=x"] {
                let after = open(query, browser)
                XCTAssertEqual(after.status, before.status)
                XCTAssertEqual(after.body, before.body)
                XCTAssertEqual(after.headers, before.headers)
            }
        }
        for word in ["Robin", "Studio Mac", "relay.example.com"] { XCTAssertFalse(text(before).contains(word), word) }
        XCTAssertEqual(post(["action": "end", "share": share.id.description], strange).body,
                       post(["action": "end", "share": ShareID().description], strange).body)
        XCTAssertTrue(isLive(share.id))
    }

    // MARK: - Which requests may end a share

    func testABrowserThatWaitsForItsCodeIsNotTheOwnerUnderAnyCookie() throws {
        let share = try harness.share("Robin")
        var waiting = Browser()
        waiting.keep(post(["action": "sign-in"], waiting))
        let value = try XCTUnwrap(waiting.cookies[SharingCookies.ownerAsking.name])
        for cookies in [[SharingCookies.ownerAsking.name: value], [SharingCookies.owner.name: value],
                        [SharingCookies.guest.name: value], [SharingCookies.guestAsking.name: value]] {
            waiting.cookies = cookies
            XCTAssertFalse(text(open("", waiting)).contains("Robin"), "\(cookies.keys)")
            _ = post(["action": "end", "share": share.id.description, "token": value], waiting)
            _ = post(["action": "stop-all", "token": value], waiting)
            XCTAssertTrue(isLive(share.id), "\(cookies.keys)")
        }
    }

    func testEndNeedsTheOwnersCookieThisPagesFormAndItsToken() throws {
        let owner = try signedIn()
        let (robin, priya) = (try harness.share("Robin").id, try harness.share("Priya").id)
        let form = try fields("End the share of Robin", on: open("", owner))
        var guest = Browser()
        try harness.letIn(&guest, to: try harness.share("Nina"))
        var waiting = Browser()
        waiting.keep(post(["action": "sign-in"], waiting))
        // The cookie of a browser that waits, or of a guest, under the owner's name.
        var disguised = Browser()
        disguised.cookies[SharingCookies.owner.name] = waiting.cookies[SharingCookies.ownerAsking.name]

        for browser in [Browser(), guest, waiting, disguised] {
            XCTAssertEqual(post(form, browser).status, 403)
        }
        for changes in [["origin": nil], ["origin": "null"], ["origin": "https://other.example.com"], ["sec-fetch-site": "same-site"],
                        ["sec-fetch-site": nil], ["sec-fetch-mode": "cors"], ["sec-fetch-dest": "iframe"]] as [[String: String?]] {
            XCTAssertEqual(post(form, owner, changing: changes).status, 403, "\(changes)")
        }
        for (field, value) in [("token", ""), ("token", HostCookie.freshValue()), ("share", priya.description)] {
            XCTAssertEqual(post(form.merging([field: value]) { $1 }, owner).status, 403, field)
        }
        XCTAssertEqual(post(["action": "stop-all", "token": try XCTUnwrap(form["token"])], owner).status, 403,
                       "a token of End does not stop everything")
        XCTAssertEqual(harness.send("GET", Self.path + "?action=end&share=\(robin)&token=\(form["token"] ?? "")", .load, owner).status, 200)
        XCTAssertTrue(isLive(robin) && isLive(priya), "nothing was ended")
        XCTAssertEqual(post(form, owner).status, 303)
        XCTAssertFalse(isLive(robin))
        XCTAssertTrue(isLive(priya))
    }

    func testATokenIsWorthNothingInAnotherSignInOrAfterSigningOut() throws {
        var (first, second) = (try signedIn(), try signedIn())
        let share = try harness.share("Robin").id
        let form = try fields("End the share of Robin", on: open("", first))
        XCTAssertEqual(post(form, second).status, 403)
        let out = post(try fields("Sign out", on: open("", first)), first)
        XCTAssertEqual(out.headers["Location"], Self.path)
        XCTAssertEqual(post(form, first).status, 403, "the cookie it came with is signed out")
        first.keep(out)
        XCTAssertNil(first.cookies[SharingCookies.owner.name])
        XCTAssertTrue(text(open("", first)).contains("Sharing on this Mac"))
        XCTAssertTrue(text(open("", second)).contains("Robin"), "the other browser stays signed in")
        try signIn(&first)
        XCTAssertEqual(post(form, first).status, 403)
        XCTAssertTrue(isLive(share))
        second.cookies = [:]
    }

    func testOnlyAWindowOfASignedInBrowserKeepsItsConnection() throws {
        let owner = try signedIn()
        let before = harness.reports.values.count
        var waiting = Browser()
        waiting.keep(post(["action": "sign-in"], waiting))
        _ = open("", waiting)
        _ = open()
        _ = harness.send("GET", Self.path, .fetch, owner)
        XCTAssertEqual(harness.reports.values.count, before)
        XCTAssertEqual(open("", owner, changing: ["sec-fetch-site": "same-site"]).status, 200, "the relay's page links here")
        XCTAssertEqual(harness.reports.values.count, before + 1)
    }

    func testTheOwnersCookieOpensNothingOfAGuest() throws {
        let owner = try signedIn()
        _ = try harness.share("Robin")
        let asGuest = Browser(cookies: [SharingCookies.guest.name: try XCTUnwrap(owner.cookies[SharingCookies.owner.name])])
        for browser in [owner, asGuest] {
            XCTAssertNotEqual(harness.send("GET", GuestPath.watch, .load, browser).status, 200)
            XCTAssertNotEqual(harness.send("GET", GuestPath.socket, .socket, browser).status, 101)
        }
    }

    // MARK: - Limits and lanes

    func testStrangersUpToTheirLimitDoNotDelayAnEndFromTheSameAddress() throws {
        let owner = try signedIn()
        let share = try harness.share("Robin").id
        var stranger = Browser()
        stranger.address = owner.address
        var refused = 0
        for _ in 0...(TimingConstants.sharingPagesPerWindow) where open("", stranger).status == 429 { refused += 1 }
        XCTAssertGreaterThan(refused, 0)
        let form = try fields("End the share of Robin", on: open("", owner))
        XCTAssertEqual(post(form, owner).status, 303)
        XCTAssertFalse(isLive(share))
        let request = HTTPRequest(method: "POST", path: Self.path, query: "", headers: [:], body: Data())
        XCTAssertEqual(harness.responder.lane(request), .authorization, "never the guests' lane")
    }

    func testOtherMethodsAndLargeBodiesAreRefused() throws {
        let owner = try signedIn()
        XCTAssertEqual(harness.send("DELETE", Self.path, .load, owner).status, 405)
        XCTAssertEqual(harness.send("POST", Self.path, .form, owner, form: ["action": String(repeating: "x", count: 70_000)]).status, 413)
    }

    // MARK: - What an End shows

    func testAnEndedShareKeepsItsRowWithoutAButtonUntilThePageIsReloaded() throws {
        let owner = try signedIn()
        let robin = try harness.share("Robin")
        _ = try harness.share("Priya")
        var guest = Browser()
        try harness.letIn(&guest, to: robin)
        XCTAssertTrue(connections.connect(harness.engine.watcher(for: try harness.guest(guest), from: "192.0.2.61", page: nil)))

        let list = open("", owner)
        XCTAssertTrue(text(list).contains("<h1>Robin is watching</h1>"))
        XCTAssertTrue(text(list).contains("Ends 2 shares and disconnects Robin."))
        let answer = post(try fields("End the share of Robin", on: list), owner)
        XCTAssertTrue(answer.headers["Location"]?.hasSuffix("#result") == true)
        _ = try harness.share("Nina")
        let after = text(try follow(answer, owner))
        XCTAssertFalse(connections.isConnected(robin.id))
        XCTAssertTrue(after.contains("<title>Robin\u{2019}s share ended - Sharing</title>"))
        XCTAssertTrue(after.contains("<h1>Nobody is watching</h1>"))
        XCTAssertTrue(after.contains("id=\"result\" tabindex=\"-1\""))
        XCTAssertTrue(after.contains("Disconnected. Their link and browser are refused."))
        XCTAssertFalse(after.contains("End the share of Robin"))
        let order = ["<span class=\"name\">Robin", ">Priya</a>", ">Nina</a>"].map { after.range(of: $0)?.lowerBound }
        XCTAssertEqual(order.compactMap { $0 }.count, 3)
        XCTAssertEqual(order.compactMap { $0 }, order.compactMap { $0 }.sorted(), "the row stays, and a share made meanwhile goes last")

        let reloaded = text(open("", owner, changing: ["sec-fetch-site": "same-origin"]))
        XCTAssertFalse(reloaded.contains("id=\"result\""))
        XCTAssertTrue(reloaded.contains("From this page"), "it is among those that ended")
    }

    func testAnEndWorksFromAPageTheMacForgotAndShowsItsAnswer() throws {
        let owner = try signedIn()
        let share = try harness.share("Robin").id
        var form = try fields("End the share of Robin", on: open("", owner))
        form["view"] = HostCookie.freshValue()
        let after = text(try follow(post(form, owner), owner))
        XCTAssertFalse(isLive(share))
        XCTAssertTrue(after.contains("Was not watching. Their link is refused."))
        XCTAssertTrue(after.contains("<h1>Nobody is watching</h1>"))
    }

    func testEndingAShareThatIsOverSaysHowItEnded() throws {
        let owner = try signedIn()
        let share = try harness.share("Robin").id
        let form = try fields("End the share of Robin", on: open("", owner))
        _ = harness.engine.end(share, from: .mac)
        let after = text(try follow(post(form, owner), owner))
        XCTAssertTrue(after.contains("share had already ended"))
        XCTAssertTrue(after.contains("<strong>Already ended "))
        XCTAssertTrue(after.contains("On your Mac. Nothing changed now."))
        XCTAssertEqual(post(form.merging(["share": ShareID().description]) { $1 }, owner).status, 403)
    }

    func testStopAllEndsEveryShareAndSaysSo() throws {
        let owner = try signedIn()
        let shares = try ["Robin", "Priya"].map { try harness.share($0).id }
        let after = text(try follow(post(try fields("Stop all sharing", on: open("", owner)), owner), owner))
        XCTAssertFalse(shares.contains(where: isLive))
        XCTAssertTrue(after.contains("<h1>All sharing is stopped</h1>"))
        XCTAssertTrue(after.contains("2 shares ended at "))
        XCTAssertEqual(after.components(separatedBy: "id=\"result\"").count, 2, "one answer takes the focus")
        XCTAssertFalse(after.contains("<details"), "nothing is left to stop")
    }

    func testAnEndThatCannotBeSavedSaysEveryonesShareEnded() throws {
        let owner = try signedIn()
        _ = try harness.share("Robin")
        _ = try harness.share("Priya")
        let form = try fields("End the share of Robin", on: open("", owner))
        try harness.shares.directory.setWrites(of: SharingStateFile.sharesFileName, possible: false)
        let after = text(try follow(post(form, owner), owner))
        XCTAssertTrue(after.contains("<h1>Everyone\u{2019}s share ended</h1>"))
        XCTAssertTrue(after.contains("not only Robin\u{2019}s."))
        XCTAssertEqual(after.components(separatedBy: "<tr class=\"done\">").count, 3)
    }

    func testAnEndThatCanNeitherBeSavedNorRemovedKeepsItsButton() throws {
        let owner = try signedIn()
        _ = try harness.share("Robin")
        _ = try harness.share("Priya")
        let form = try fields("End the share of Robin", on: open("", owner))
        try harness.shares.directory.setWritable(false)
        defer { try? harness.shares.directory.setWritable(true) }
        let page = try follow(post(form, owner), owner)
        XCTAssertTrue(text(page).contains(", not saved</strong>"))
        XCTAssertTrue(text(page).contains("id=\"repair\""))
        XCTAssertTrue(text(page).contains(">Priya</a>"), "no other share ended")
        try harness.shares.directory.setWritable(true)
        let after = text(try follow(post(try fields("End the share of Robin again", on: page), owner), owner))
        XCTAssertFalse(after.contains("id=\"repair\""))
        XCTAssertTrue(after.contains("<strong>Ended "))
    }

    func testEndingAgainKeepsWhatTheFirstEndDid() throws {
        let owner = try signedIn()
        let robin = try harness.share("Robin")
        var guest = Browser()
        try harness.letIn(&guest, to: robin)
        XCTAssertTrue(connections.connect(harness.engine.watcher(for: try harness.guest(guest), from: nil, page: nil)))
        let form = try fields("End the share of Robin", on: open("", owner))
        try harness.shares.directory.setWritable(false)
        let page = try follow(post(form, owner), owner)
        try harness.shares.directory.setWritable(true)
        let answer = post(try fields("End the share of Robin again", on: page), owner)
        XCTAssertTrue(text(try follow(answer, owner)).contains("Disconnected. Their link and browser are refused."))
        XCTAssertTrue(text(try follow(post(form, owner), owner)).contains("Disconnected. Their link and browser are refused."),
                      "one press more changes nothing")
    }

    func testTheAnswerToStopAllSurvivesASecondPressAndGoesWithANewShare() throws {
        let owner = try signedIn()
        _ = try harness.share("Robin")
        let form = try fields("Stop all sharing", on: open("", owner))
        _ = post(form, owner)
        let answer = post(form, owner)
        XCTAssertTrue(text(try follow(answer, owner)).contains("1 share ended at "))
        _ = try harness.share("Nina")
        let after = text(try follow(answer, owner))
        XCTAssertFalse(after.contains("stopped"))
        XCTAssertFalse(after.contains("Nobody can join"))
        XCTAssertTrue(after.contains(">Nina</a>"))
    }

    func testAnEndWhileTheListCannotBeReadIsAnswered() throws {
        let owner = try signedIn()
        _ = try harness.share("Robin")
        _ = try harness.share("Priya")
        let form = try fields("End the share of Robin", on: open("", owner))
        try PrivateFile.replace(path: harness.shares.directory.file(SharingStateFile.sharesFileName), data: Data("{".utf8))
        _ = harness.engine.registry.noticeExternalChanges()
        let after = text(try follow(post(form, owner), owner))
        XCTAssertTrue(after.contains("<h1>Everyone\u{2019}s share ended</h1>"))
        XCTAssertTrue(after.contains("could not read its list of shares, so it removed it"))
        XCTAssertFalse(after.contains("disk is not full"))
    }

    func testABrowserThatComesBackAfterTheEndIsCountedButNotThePageItself() throws {
        let robin = try harness.share("Robin")
        var guest = Browser()
        try harness.letIn(&guest, to: robin)
        _ = harness.engine.end(robin.id, from: .mac)
        _ = harness.send("GET", GuestPath.watch, .load, guest, changing: ["sec-fetch-site": "same-origin"])
        XCTAssertEqual(harness.engine.log.record(robin.id)?.refusedCount, 0)
        _ = harness.send("GET", GuestPath.watch, .load, guest, changing: ["sec-fetch-site": "none"])
        XCTAssertEqual(harness.engine.log.record(robin.id)?.refusedCount, 1)
    }

    func testOnlyAPageThePersonOpenedHasButtons() throws {
        let owner = try signedIn()
        let share = try harness.share("Robin").id
        for query in ["", "?share=\(share)"] {
            for (site, hasButtons) in [("none", true), ("same-origin", true), ("same-site", false), ("cross-site", false)] {
                let page = text(open(query, owner, changing: ["sec-fetch-site": site]))
                XCTAssertEqual(page.contains("<form"), hasButtons, site + query)
                XCTAssertNotEqual(page.contains("Show the End buttons"), hasButtons, site + query)
                XCTAssertTrue(page.contains("Robin"))
            }
        }
    }
}
