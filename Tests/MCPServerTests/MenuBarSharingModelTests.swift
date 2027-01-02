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
                       admitted: Date? = nil, trouble: GuestTrouble? = nil) throws -> SharedWith {
        let id = ShareID()
        let record = ShareRecord(Share(id: id, name: name, createdAt: now, endsAt: now.addingTimeInterval(3_600), links: []))
        return SharedWith(id: id, name: name, createdAt: now, endsAt: now.addingTimeInterval(3_600), state: state,
                          browser: admitted == nil ? nil : "Safari on Mac", admittedAt: admitted, link: .none, waiting: waiting,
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

    func testTheFirstPageSaysWhatKeepsAGuestAway() throws {
        var all = MenuBarFacts()
        all.sharing = facts([try share("Robin", admitted: now), try share("Leo")], page: nil)
        XCTAssertEqual(MenuBarSharingModel.firstPage(all), .relayOff(["Robin"]), "Leo was never let in")
        all.relayOn = true
        XCTAssertEqual(MenuBarSharingModel.firstPage(all), .notReady(MenuBarSharingText.notReachable))
        all.agentOutdated = true
        XCTAssertEqual(MenuBarSharingModel.firstPage(all), .notReady(MenuBarSharingText.agentTooOld))
        all.sharing = facts([])
        XCTAssertEqual(MenuBarSharingModel.firstPage(all), .form)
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

    func testAnotherSignInNeverTakesThePlaceOfTheOneShown() {
        let mine = ShownSignIn(waiting: OwnerSignInWaiting(id: UUID(), since: now, browser: "Chrome", address: "a"), code: "KXTB-RWQM")
        let other = ShownSignIn(waiting: OwnerSignInWaiting(id: UUID(), since: now.addingTimeInterval(5), browser: "Chrome", address: "b"),
                                code: "AAAA-BBBB")
        let chosen = mine.waiting.id
        XCTAssertEqual(MenuBarSharingModel.signIn((.signIns([mine, other]), false), chosen: chosen, browsers: [], known: []),
                       .waiting(mine, others: 1))
        XCTAssertEqual(MenuBarSharingModel.signIn((.signIns([other]), false), chosen: chosen, browsers: [], known: []), .over(others: 1))
        XCTAssertEqual(MenuBarSharingModel.signIn((.signIns([mine]), true), chosen: chosen, browsers: [], known: []), .noAnswer)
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

    func testMoreTimeOffersOnlyWhatEndsLater() {
        let choices = [MenuBarDuration.hour, MenuBarDuration.day]
        XCTAssertEqual(MenuBarDuration.later(than: now.addingTimeInterval(7_200), among: choices, at: now).seconds, MenuBarDuration.day)
        XCTAssertNil(MenuBarDuration.later(than: now.addingTimeInterval(200_000), among: choices, at: now).seconds)
        XCTAssertEqual(MenuBarDuration(choice: nil, typed: " 2h ").seconds, 7_200)
    }
}
