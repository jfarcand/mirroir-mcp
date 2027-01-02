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
// ABOUTME: Tests of what the owner's pages say, for shares in every state, and that no name or address becomes markup.
// ABOUTME: The pages load nothing, and their policy allows exactly the stylesheet they carry.

import HelperLib
import XCTest
@testable import mirroir_mcp

final class OwnerPageTests: XCTestCase {

    private let clock = SharingClock()
    private let directory = SharingDirectory()
    private let connections = StandInConnections()
    private static let day = 86_400

    override func tearDownWithError() throws { try directory.remove() }

    private func engine() throws -> SharingEngine {
        let clock = clock
        let registry = try ShareRegistry(directory: directory.path, reloadInterval: 0, now: { clock.now },
                                         uptime: { clock.now.timeIntervalSince1970 })
        let log = ShareLog(directory: directory.path, isServe: true, retentionDays: 14, now: { clock.now })
        let engine = SharingEngine(registry: registry, log: log, now: { clock.now }, cutWait: 0.05)
        engine.watch(connections)
        return engine
    }

    private func letIn(_ name: String, _ engine: SharingEngine, for seconds: Int = 86_400) throws -> GuestIdentity {
        let (share, token) = try engine.share(with: name, lasting: seconds)
        let admitted = try engine.admit(browserHash: "browser-" + name, label: "Safari on Mac", link: OAuthSecret.hash(token), to: share.id)
        return GuestIdentity(share: share.id, admission: try XCTUnwrap(admitted.admission).id)
    }

    private func browser(_ label: String = "Chrome on Mac") -> OwnerBrowser {
        OwnerBrowser(id: UUID(), cookieHash: "", label: label, signedInAt: clock.now, lastUsedAt: clock.now)
    }

    private func context(_ list: SharingList, mac: String = "Studio Mac", relay: String? = nil,
                         views: OwnerViews = OwnerViews(), isFromAnotherSite: Bool = false) -> OwnerPageContext {
        let browser = browser()
        return OwnerPageContext(
            session: OwnerSession(browser: browser, cookie: "cookie"), mac: OwnerMac(name: mac, relay: relay.map(OwnerMac.Relay.init(url:))),
            view: views.view(nil, of: browser.id, showing: list), clock: SharingText.Clock(now: list.at), keptDays: 90,
            closing: [], isFromElsewhere: false, isFromAnotherSite: isFromAnotherSite)
    }

    private func page(_ engine: SharingEngine, hasPicture: Bool = true, mac: String = "Studio Mac", relay: String? = nil) -> String {
        let list = engine.list()
        let context = context(list, mac: mac, relay: relay)
        return GuestRoutesHarness.text(OwnerListPage(list: list, browsers: [context.session.browser, browser("Safari on iPad")],
                                                     hasPicture: hasPicture, context: context).response)
    }

    func testTheHeadingNamesWhoIsWatching() throws {
        let engine = try engine()
        XCTAssertTrue(page(engine).contains("<h1>You are not sharing this iPhone</h1>"))
        for (name, heading) in [("Robin", "Robin is watching"), ("Nina", "Robin and Nina are watching"), ("Alex", "and 2 others are watching")] {
            let guest = try letIn(name, engine)
            XCTAssertTrue(connections.connect(engine.watcher(for: guest, from: nil, page: nil)))
            let text = page(engine)
            let found = text.contains(heading) || name == "Nina" && text.contains("Nina and Robin are watching")
            XCTAssertTrue(found, heading)
        }
    }

    func testEveryStateHasItsWords() throws {
        let engine = try engine()
        let soon = try letIn("Marcus", engine, for: 1_080)
        XCTAssertTrue(connections.connect(engine.watcher(for: soon, from: "192.0.2.1", page: nil)))
        clock.move(60)
        connections.leave(soon.share)
        let (_, waiting) = try engine.share(with: "Priya", lasting: Self.day)
        _ = engine.ask(link: waiting, browser: "b1", label: "Safari", address: "192.0.2.2")
        let (_, doubled) = try engine.share(with: "Nina", lasting: Self.day)
        _ = engine.ask(link: doubled, browser: "b2", label: "Safari", address: "192.0.2.2")
        _ = engine.ask(link: doubled, browser: "b3", label: "Safari", address: "192.0.2.3")
        _ = try engine.share(with: "Alex", lasting: Self.day)
        let text = page(engine)
        for words in ["Waiting for you", "Let them in with mirroir on your Mac", "Needs a new link", "Two browsers opened it, ",
                      "Never let in", "Last seen ", "<small class=\"left\">In 17 min</small>", "1 min<small>1 visit</small>", "Never watched"] {
            XCTAssertTrue(text.contains(words), words)
        }
        XCTAssertEqual(text.components(separatedBy: ">End</button>").count, 5, "each can be ended")
    }

    func testWithoutAPictureNobodyCanWatchAndSharesCanStillBeEnded() throws {
        let engine = try engine()
        XCTAssertFalse(page(engine, hasPicture: false).contains("live view is off"), "nothing is shared")
        _ = try engine.share(with: "Robin", lasting: Self.day)
        let text = page(engine, hasPicture: false)
        XCTAssertTrue(text.contains("<h1>Nobody can watch now</h1>"))
        XCTAssertTrue(text.contains("The live view is off on this Mac."))
        XCTAssertTrue(text.contains("End the share of Robin"))
    }

    func testAListThatCannotBeReadCanStillBeStopped() throws {
        let engine = try engine()
        _ = try engine.share(with: "Robin", lasting: Self.day)
        try Data("{".utf8).write(to: URL(fileURLWithPath: directory.file(SharingStateFile.sharesFileName)))
        clock.move(5)
        engine.tick()
        XCTAssertTrue(engine.list().isUnreadable)
        let text = page(engine)
        XCTAssertTrue(text.contains("cannot read its list of shares"))
        XCTAssertTrue(text.contains("Removes the list that cannot be read."))
        XCTAssertTrue(text.contains("value=\"stop-all\""))
    }

    func testTheRelayIsNamedOnlyWhenThereIsOne() throws {
        let engine = try engine()
        XCTAssertFalse(page(engine).contains("class=\"back\""))
        XCTAssertTrue(page(engine, relay: "https://relay.example.com").contains("<a class=\"back\" href=\"https://relay.example.com\">"))
        let share = try letIn("Robin", engine).share
        let record = try XCTUnwrap(engine.log.record(share))
        for (relay, hasUsage) in [(nil, false), ("https://relay.example.com", true)] as [(String?, Bool)] {
            let text = GuestRoutesHarness.text(OwnerSharePage.response(record, live: nil, isUnreadable: false, context(engine.list(), relay: relay)))
            XCTAssertEqual(text.contains("https://relay.example.com/usage"), hasUsage)
        }
    }

    func testAShareSaysWhatHappenedNewestFirst() throws {
        let engine = try engine()
        let robin = try letIn("Robin", engine)
        clock.move(60)
        XCTAssertTrue(connections.connect(engine.watcher(for: robin, from: "198.51.100.24", page: nil)))
        clock.move(2_520)
        let list = engine.list()
        let record = try XCTUnwrap(engine.log.record(robin.share))
        let text = GuestRoutesHarness.text(OwnerSharePage.response(record, live: list.shares.first, isUnreadable: false, context(list)))
        for words in ["Watching since ", "42 min so far", "Safari on Mac, as reported", "<dd>198.51.100.24</dd>",
                      ">End this share</button>", "One at a time"] { XCTAssertTrue(text.contains(words), words) }
        let order = ["42 min so far", "Browser admitted", "Share made on this Mac"].compactMap { text.range(of: $0)?.lowerBound }
        XCTAssertEqual(order.count, 3)
        XCTAssertEqual(order, order.sorted())
        _ = engine.end(robin.share, from: .mac)
        let over = GuestRoutesHarness.text(OwnerSharePage.response(
            try XCTUnwrap(engine.log.record(robin.share)), live: nil, isUnreadable: false, context(engine.list())))
        XCTAssertTrue(over.contains("Was until"))
        XCTAssertFalse(over.contains("End this share"))
    }

    // MARK: - What a page is made of

    func testNoNameOrAddressBecomesMarkup() throws {
        let engine = try engine()
        let bad = "<b>\"'&"
        let guest = try letIn(bad, engine)
        XCTAssertTrue(connections.connect(engine.watcher(for: guest, from: bad, page: nil)))
        let list = engine.list()
        let context = context(list, mac: bad)
        let record = try XCTUnwrap(engine.log.record(guest.share))
        let live = GuestRoutesHarness.text(OwnerListPage(list: list, browsers: [browser(bad)], hasPicture: true, context: context).response)
        let share = GuestRoutesHarness.text(OwnerSharePage.response(record, live: list.shares.first, isUnreadable: false, context))
        _ = engine.end(guest.share, from: .page)
        let over = page(engine, mac: bad)
        for text in [live, share, over] {
            XCTAssertFalse(text.contains("<b>"))
            XCTAssertFalse(text.contains("\"'&"))
            XCTAssertTrue(text.contains("&lt;b&gt;&quot;&#39;&amp;"))
        }
    }

    func testAPageLoadsNothingAndItsPolicyAllowsItsOwnStylesheet() throws {
        let engine = try engine()
        _ = try engine.share(with: "Robin", lasting: Self.day)
        let list = engine.list()
        let context = context(list)
        let pages = [OwnerPages.signIn, OwnerPages.code(address: "https://x/owner/sharing", wrongCode: true), OwnerPages.requestOver,
                     OwnerPages.nothingChanged, OwnerPages.notFromHere, OwnerPages.tooManyRequests(retryAfter: 9),
                     OwnerListPage(list: list, browsers: [], hasPicture: true, context: context).response]
        for page in pages {
            let text = GuestRoutesHarness.text(page)
            let style = try XCTUnwrap(text.components(separatedBy: "<style>").last?.components(separatedBy: "</style>").first)
            let policy = try XCTUnwrap(page.headers["Content-Security-Policy"])
            XCTAssertTrue(policy.contains(OAuthPages.hashSource(of: style)))
            XCTAssertTrue(policy.contains("frame-ancestors 'none'"))
            XCTAssertEqual(page.headers["Cache-Control"], "no-store")
            XCTAssertEqual(page.headers["Cross-Origin-Opener-Policy"], "same-origin")
            for word in ["<script", " style=\"", " src=", "@import", "url(http"] { XCTAssertFalse(text.contains(word), word) }
        }
    }

    // MARK: - Views

    func testEachBrowserKeepsItsOwnFewViews() throws {
        let engine = try engine()
        let views = OwnerViews()
        let (mine, other) = (UUID(), UUID())
        let list = engine.list()
        let first = views.view(nil, of: mine, showing: list)
        XCTAssertEqual(views.view(first.id, of: mine, showing: list).id, first.id)
        XCTAssertNotEqual(views.view(first.id, of: other, showing: list).id, first.id, "a view is one browser's")
        for _ in 0..<TimingConstants.sharingViewsPerBrowser { _ = views.view(nil, of: mine, showing: list) }
        XCTAssertNotEqual(views.view(first.id, of: mine, showing: list).id, first.id, "the one used longest ago is forgotten")
        let kept = views.view(nil, of: mine, showing: list)
        views.forget(mine)
        XCTAssertNotEqual(views.view(kept.id, of: mine, showing: list).id, kept.id)
    }

    func testAShareThatCannotBeReadIsNotSaidToBeOver() throws {
        let engine = try engine()
        let share = try letIn("Robin", engine).share
        let record = try XCTUnwrap(engine.log.record(share))
        let text = GuestRoutesHarness.text(OwnerSharePage.response(record, live: nil, isUnreadable: true, context(engine.list())))
        XCTAssertTrue(text.contains("Cannot be read now"))
        XCTAssertTrue(text.contains("cannot read its list of shares"))
        XCTAssertFalse(text.contains("Ended"))
        XCTAssertFalse(text.contains("Was until"))
    }

    func testAnAddressIsTheRelaysWordOnlyWhenThereIsARelay() throws {
        let engine = try engine()
        let guest = try letIn("Robin", engine)
        XCTAssertTrue(connections.connect(engine.watcher(for: guest, from: "198.51.100.24", page: nil)))
        let list = engine.list()
        let record = try XCTUnwrap(engine.log.record(guest.share))
        let text = GuestRoutesHarness.text(OwnerSharePage.response(
            record, live: list.shares.first, isUnreadable: false, context(list, relay: "https://relay.example.com")))
        XCTAssertTrue(text.contains("198.51.100.24, as reported by the relay"))
        XCTAssertTrue(text.contains("kept 90 days on this Mac"), "what this Mac is set to, not a constant")
    }

    func testAPageAnotherSiteOpenedEndsNothingWithOnePress() throws {
        let engine = try engine()
        let robin = try letIn("Robin", engine).share
        let list = engine.list()
        let context = context(list, isFromAnotherSite: true)
        let record = try XCTUnwrap(engine.log.record(robin))
        for page in [OwnerListPage(list: list, browsers: [], hasPicture: true, context: context).response,
                     OwnerSharePage.response(record, live: list.shares.first, isUnreadable: false, context)] {
            let text = GuestRoutesHarness.text(page)
            let forms = text.components(separatedBy: "<form").dropLast()
            XCTAssertGreaterThan(forms.count, 1)
            for before in forms {
                XCTAssertGreaterThan(before.components(separatedBy: "<details").count - 1, 0)
                XCTAssertTrue(before.hasSuffix("</p>"), "the form is in a panel that is closed")
            }
        }
    }
}
