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
// ABOUTME: Tests for what mirroir.app's menu shows of sharing: rows, notices and their order, and the states of the code windows.
// ABOUTME: Pure values; the session that reads the agent is in MenuBarSharingTests.

import Foundation
import HelperLib
import XCTest
@testable import mirroir_mcp

final class MenuBarSharingModelTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_798_000_000)
    private var clock: SharingText.Clock { .init(now: now, timeZone: TimeZone(identifier: "UTC") ?? .current) }

    private func share(_ name: String, _ state: SharedWith.State = .notWatching(lastSeen: nil), waiting: GuestWaiting? = nil,
                       admitted: Date? = nil, trouble: GuestTrouble? = nil, link: SharedWith.Link = .none) throws -> SharedWith {
        let id = ShareID()
        let record = ShareRecord(Share(id: id, name: name, createdAt: now, endsAt: now.addingTimeInterval(3_600), links: []))
        return SharedWith(id: id, name: name, createdAt: now, endsAt: now.addingTimeInterval(3_600), state: state,
                          browser: admitted == nil ? nil : "Safari on Mac", admittedAt: admitted, link: link, waiting: waiting,
                          trouble: trouble, figures: ShareFigures(record, at: now))
    }

    private func waiting(_ browser: String = "Firefox on Windows") -> GuestWaiting {
        GuestWaiting(id: UUID(), since: now, browser: browser, address: "198.51.100.61")
    }

    private func facts(_ shares: [SharedWith], signIns: [OwnerSignInWaiting] = [], unreadable: Bool = false,
                       page: String? = "https://mac.example.com/owner/sharing") -> MenuBarSharingFacts {
        MenuBarSharingFacts(view: SharingView(list: SharingList(at: now, shares: shares, ended: [], isUnreadable: unreadable),
                                              signIns: signIns, browsers: [], page: page))
    }

    private func titles(_ items: [MenuBarItem]) -> [String] {
        items.map { item in
            switch item {
            case .heading(let title), .command(let title, _, _, _): return title
            case .person(let person): return person.name
            default: return "?"
            }
        }
    }

    func testNobodyHasOnlyShareAndManage() {
        XCTAssertEqual(titles(MenuBarSharingModel.items(MenuBarSharingFacts(), clock)), ["Share this iPhone…", "Manage sharing…"])
        XCTAssertTrue(MenuBarSharingModel.notices(MenuBarSharingFacts()).isEmpty)
    }

    func testEachRowActsOnItsOwnShareById() throws {
        let robin = try share("Robin", .watching(since: now), admitted: now)
        let priya = try share("Priya", waiting: waiting())
        let items = MenuBarSharingModel.items(facts([priya, robin]), clock)
        XCTAssertEqual(titles(items), ["Shared with", "Robin", "Priya", "Share this iPhone…", "Manage sharing…", "Stop all sharing…"])
        guard case .person(let first) = items[1], case .person(let second) = items[2] else { return XCTFail("no rows") }
        XCTAssertEqual(first.groups.last, [.init(title: "End Robin's share", action: .sharing(.end(robin.id)))])
        XCTAssertEqual(first.facts.last, "Safari on Mac, as reported")
        XCTAssertEqual(second.groups.first, [.init(title: "Check and let in…", action: .sharing(.letIn(priya.id)))])
        XCTAssertEqual(second.detail, "Link opened, waiting for you")
    }

    func testAnUnsavedEndCanOnlyBeEndedAgain() throws {
        let robin = try share("Robin", .endNotSaved(at: now))
        guard case .person(let row) = MenuBarSharingModel.items(facts([robin]), clock)[1] else { return XCTFail("no row") }
        XCTAssertEqual(row.groups.flatMap { $0 }.map(\.title), ["Details…", "End again"])
    }

    func testTheSixthGuestIsInTheWindow() throws {
        let shares = try (1...7).map { try share("Guest \($0)", .watching(since: now)) }
        let items = MenuBarSharingModel.items(facts(shares), clock)
        XCTAssertEqual(titles(items).filter { $0.hasPrefix("Guest") }.count, MenuBarSharingModel.mostRows)
        XCTAssertTrue(titles(items).contains("All 7 guests…"))
    }

    func testAnUnreadableListCanStillBeStopped() {
        let unreadable = facts([], unreadable: true)
        XCTAssertEqual(titles(MenuBarSharingModel.items(unreadable, clock)).last, "Stop all sharing…")
        XCTAssertEqual(MenuBarSharingModel.notices(unreadable).map(\.action), [.sharing(.stopAll)])
    }

    func testAnEndThatCouldComeBackIsSaidFirstAndNeverHidden() throws {
        let robin = try share("Robin", .endNotSaved(at: now))
        let priya = try share("Priya", waiting: waiting())
        var all = MenuBarFacts()
        all.sharing = facts([robin, priya])
        all.hostname = "mac.example.com"
        all.hasAgent = true
        all.pairingLoss = .revoked
        let notices = MenuBarModel.notices(all)
        XCTAssertEqual(notices.first?.title, "Robin's share could come back")
        XCTAssertEqual(notices.first?.second?.title, "Show the folder")
        XCTAssertTrue(notices.contains { $0.title == "Someone opened Priya's link" })
        XCTAssertTrue(notices.contains { $0.title == "This Mac was revoked" }, "the others still show")
        XCTAssertEqual(MenuBarModel.icon(all), .problem)
    }

    func testANoticeHoldsNoCodeAndCleansWhatABrowserSays() throws {
        let bad = try share("Priya", waiting: waiting("Fire\u{1B}[31mfox\u{202E}"))
        let notice = try XCTUnwrap(MenuBarSharingModel.notices(facts([bad])).first)
        XCTAssertFalse(notice.text.unicodeScalars.contains("\u{1B}"))
        XCTAssertFalse(notice.text.unicodeScalars.contains("\u{202E}"))
        XCTAssertTrue(notice.text.contains("as reported"))
    }

    func testWhatRestartsTheAgentIsAskedFirst() {
        XCTAssertTrue(MenuBarSharingModel.restartsAgent(.setRelay(on: false)))
        XCTAssertTrue(MenuBarSharingModel.restartsAgent(.updateAgent))
        XCTAssertFalse(MenuBarSharingModel.restartsAgent(.sharing(.stopAll)))
        XCTAssertFalse(MenuBarSharingModel.restartsAgent(.quit), "quitting the app leaves the agent running")
    }

    func testWhatKeepsAGuestAwayIsSaidInsteadOfThePageAskedFor() throws {
        var all = MenuBarFacts()
        all.sharing = facts([try share("Robin", admitted: now), try share("Leo")], page: nil)
        XCTAssertEqual(MenuBarSharingModel.obstacle(all), .relayOff)
        XCTAssertEqual(MenuBarSharingModel.watchAgain(all.sharing), ["Robin"], "Leo was never let in")
        all.relayOn = true
        XCTAssertEqual(MenuBarSharingModel.obstacle(all), .notReady(MenuBarSharingText.notReachable))
        all.agentOutdated = true
        XCTAssertEqual(MenuBarSharingModel.obstacle(all), .notReady(MenuBarSharingText.agentTooOld))
        all.sharing = facts([])
        XCTAssertNil(MenuBarSharingModel.obstacle(all))
        // Serve still gives its address, and nobody can reach it.
        all.pairingLoss = .revoked
        XCTAssertEqual(MenuBarSharingModel.obstacle(all), .notReady(MenuBarSharingText.notPaired))
        all.relayOn = false
        XCTAssertNil(MenuBarSharingModel.obstacle(all), "its own address needs no relay")
    }

    func testAServeStartedByHandHasItsGuestsInTheMenu() throws {
        var all = MenuBarFacts()
        XCTAssertFalse(titles(MenuBarModel.items(all, now: now)).contains("Manage sharing…"))
        all.sharing = facts([try share("Robin", .watching(since: now), admitted: now)])
        XCTAssertFalse(all.hasAgent)
        let shown = titles(MenuBarModel.items(all, now: now))
        XCTAssertTrue(shown.contains("Robin") && shown.contains("Stop all sharing…"), "\(shown)")
    }

    func testSignInsNeverTakeThePlaceOfAGuestsNotification() {
        var titles = MenuBarSharingModel.Titles()
        titles.add(.signIn("A browser asks"))
        titles.add(.guest("Robin"))
        titles.add(.signIn("2 browsers ask"))
        titles.add(.guest("Priya"))
        titles.add(.guest("Robin"))
        XCTAssertEqual([titles.next(), titles.next(), titles.next(), titles.next()], ["Robin", "Priya", "2 browsers ask", nil])
    }

    // MARK: - The windows with a code

    func testACodeShowsOnlyWhileItsConnectionIsOpen() throws {
        let code = ShownGuestCode(waiting: waiting(), mark: "R7", code: "482 719", wrongCodes: 0)
        let priya = try share("Priya", waiting: code.waiting)
        XCTAssertEqual(MenuBarSharingModel.admission((.admission(code), false), share: priya, letInBefore: nil), .waiting(code))
        XCTAssertEqual(MenuBarSharingModel.admission((.admission(code), true), share: priya, letInBefore: nil), .noAnswer)
        XCTAssertEqual(MenuBarSharingModel.admission((.admission(nil), false), share: try share("Priya"), letInBefore: nil), .requestOver)
        XCTAssertEqual(MenuBarSharingModel.admission((nil, false), share: priya, letInBefore: nil), .asking)
        XCTAssertEqual(MenuBarSharingModel.admission((.gone, true), share: nil, letInBefore: nil), .shareOver)
    }

    func testAnEarlierAdmissionIsNotTakenForThisOne() throws {
        let robin = try share("Robin", admitted: now)
        XCTAssertEqual(MenuBarSharingModel.admission((.admission(nil), false), share: robin, letInBefore: now), .requestOver)
        XCTAssertEqual(MenuBarSharingModel.admission((.admission(nil), false), share: robin, letInBefore: nil), .letIn)
    }

    func testAnotherRequestShowsNoCodeUntilItIsChecked() throws {
        let code = ShownGuestCode(waiting: waiting(), mark: "B2", code: "482 719", wrongCodes: 0)
        let priya = try share("Priya", waiting: code.waiting)
        func state(_ checked: UUID?) -> MenuBarSharingModel.Admission {
            MenuBarSharingModel.admission((.admission(code), false), share: priya, checked: checked, letInBefore: nil)
        }
        XCTAssertEqual(state(nil), .waiting(code))
        XCTAssertEqual(state(UUID()), .another(code.waiting.id))
        XCTAssertEqual(state(code.waiting.id), .waiting(code))
    }

    private func signIn(_ browser: String, after seconds: TimeInterval) -> ShownSignIn {
        ShownSignIn(waiting: OwnerSignInWaiting(id: UUID(), since: now.addingTimeInterval(seconds), browser: browser, address: "a"),
                    code: "KXTB-RWQM")
    }

    func testAStrangersLaterSignInDoesNotHideTheOwners() {
        let (mine, stranger, third) = (signIn("Mine", after: 0), signIn("Stranger", after: 5), signIn("Third", after: 9))
        let chosen = MenuBarSharingModel.filled([mine.waiting.id], from: [mine, stranger])
        XCTAssertEqual(chosen, [mine.waiting.id, stranger.waiting.id])
        XCTAssertEqual(MenuBarSharingModel.filled(chosen, from: [mine, stranger, third]), chosen, "a later one moves nobody")
        func state(_ shown: [ShownSignIn], isOver: Bool = false) -> MenuBarSharingModel.SignIn {
            MenuBarSharingModel.signIn((.signIns(shown), isOver), chosen: chosen, browsers: [], known: [])
        }
        XCTAssertEqual(state([mine, stranger, third]),
                       .places([.init(id: mine.waiting.id, shown: mine), .init(id: stranger.waiting.id, shown: stranger)], others: 1))
        XCTAssertEqual(state([mine]), .places([.init(id: mine.waiting.id, shown: mine), .init(id: stranger.waiting.id, shown: nil)], others: 0),
                       "a refused one leaves its place empty")
        XCTAssertEqual(state([mine], isOver: true), .noAnswer)
    }

    func testAskingAgainAfterARefusalGainsNoPlaceBeforeWhoWaited() {
        let (first, second) = (signIn("Stranger", after: 5), signIn("Stranger", after: 6))
        let mine = signIn("Mine", after: 0)
        let again = signIn("Stranger", after: 20)
        // Both strangers were shown, `mine` waited behind them; one was refused and asked again.
        let next = MenuBarSharingModel.next([first.waiting.id, second.waiting.id], from: [second, mine, again],
                                            seen: [first.waiting.id, second.waiting.id, mine.waiting.id])
        XCTAssertEqual(next, [second.waiting.id, mine.waiting.id])
    }

    // MARK: - Words

    func testWhatHappenedIsNewestFirstAndSaysEachThing() {
        let visit = ShareVisit(start: now.addingTimeInterval(-7_200), end: now.addingTimeInterval(-3_600), seconds: 3_600)
        let events = [ShareEvent(at: now.addingTimeInterval(-9_000), kind: .made(until: now)),
                      ShareEvent(at: now.addingTimeInterval(-8_000), kind: .wrongCode),
                      ShareEvent(at: now.addingTimeInterval(-3_600), kind: .visit(visit)),
                      ShareEvent(at: now.addingTimeInterval(-60), kind: .takenOver(sameAddress: false))]
        let lines = MenuBarSharingText.events(events, connectedSince: now.addingTimeInterval(-600), clock)
        XCTAssertEqual(lines.map(\.what).dropLast(), ["Page opened, 10 min so far", "Another connection took over, from another address",
                                                      "Page open, 1 h", "1 wrong code"])
        XCTAssertTrue(lines.last?.what.hasPrefix("You shared the iPhone, until") == true)
    }

    func testTheTimeAPageIsOpenGoesOnWithoutANewList() {
        var record = ShareRecord(Share(id: ShareID(), name: "Robin", createdAt: now, endsAt: now.addingTimeInterval(36_000), links: []))
        XCTAssertEqual(ShareFigures(record, at: now).seconds(at: now.addingTimeInterval(600)), 0, "nobody is connected")
        _ = record.visits.connected(at: now, from: nil)
        let figures = ShareFigures(record, at: now.addingTimeInterval(60))
        XCTAssertEqual(figures.seconds(at: now.addingTimeInterval(660)), 660)
        XCTAssertEqual(figures.seconds(at: now), 60, "a clock set back takes no time away")
    }

    func testManyNamesAreCounted() {
        let names = (1...20).map { "Guest \($0)" }
        XCTAssertEqual(SharingText.names(names, most: 2), "Guest 1, Guest 2 and 18 others")
        XCTAssertEqual(SharingText.names(["Robin", "Priya", "Leo"], most: 2), "Robin, Priya and 1 other")
        XCTAssertEqual(SharingText.names(["Robin", "Priya"], most: 2), "Robin and Priya")
    }

    func testMoreTimeOffersOnlyWhatEndsLater() {
        let choices = [MenuBarDuration.hour, MenuBarDuration.day]
        XCTAssertEqual(MenuBarDuration.later(than: now.addingTimeInterval(7_200), among: choices, at: now).seconds, MenuBarDuration.day)
        XCTAssertNil(MenuBarDuration.later(than: now.addingTimeInterval(200_000), among: choices, at: now).seconds)
        XCTAssertEqual(MenuBarDuration(choice: nil, typed: " 2h ").seconds, 7_200)
    }

    func testManyUnsavedEndsAreOneNotice() throws {
        let ends = try (1...6).map { try share("Guest \($0)", .endNotSaved(at: now)) }
        let notices = MenuBarSharingModel.notices(facts(ends))
        XCTAssertEqual(notices.map(\.title), ["6 shares could come back"])
        XCTAssertTrue(notices[0].text.contains(" and 2 others are disconnected"))
        XCTAssertTrue(ends.contains { notices[0].action == .sharing(.end($0.id)) }, "never every share: some are still live")
    }

    func testABusyAgentIsNotAListThatCannotBeRead() throws {
        var facts = MenuBarSharingFacts()
        facts.problem = .busy
        XCTAssertEqual(MenuBarSharingModel.notices(facts).map(\.title), ["Sharing is busy"])
        facts.problem = .unreadable("why")
        XCTAssertEqual(MenuBarSharingModel.notices(facts).map(\.text), ["why"])
        let priya = try share("Priya")
        XCTAssertEqual(MenuBarSharingModel.admission((.busy, true), share: priya, letInBefore: nil), .busy)
        XCTAssertEqual(MenuBarSharingModel.signIn((.busy, true), chosen: [], browsers: [], known: []), .busy)
    }

    func testSomeoneNeverLetInCannotWatchYet() throws {
        let leo = try share("Leo", link: .usable(until: now.addingTimeInterval(600)))
        XCTAssertEqual(MenuBarSharingText.row(leo, clock), "Not let in yet. The link works until today, 04:36")
        let robin = try share("Robin", admitted: now)
        XCTAssertTrue(MenuBarSharingText.row(robin, clock).hasPrefix("Not watching now. Can watch until"))
    }

    func testTheMenuNeverBeginsWithALine() {
        var all = MenuBarFacts()
        all.hasAgent = true
        XCTAssertNotEqual(MenuBarModel.items(all).first, .separator)
    }
}
