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
// ABOUTME: Tests signing a browser in as the owner: the code, the places, the lapse after 30 and 180 days, signing out.
// ABOUTME: Each test has its own directory and clock.

import HelperLib
import XCTest
@testable import mirroir_mcp

final class OwnerSignInTests: XCTestCase {

    private let clock = SharingClock()
    private let directory = SharingDirectory()
    private static let day: TimeInterval = 86_400

    override func tearDownWithError() throws { try directory.remove() }

    private func desk() -> OwnerSignInDesk {
        let clock = clock
        return OwnerSignInDesk(now: { clock.now }, uptime: { clock.now.timeIntervalSince1970 })
    }

    private func store() -> OwnerBrowserStore {
        let clock = clock
        return OwnerBrowserStore(directory: directory.path, now: { clock.now })
    }

    private func wrong(_ code: String) -> String { code == "BBBBBBBB" ? "CCCCCCCC" : "BBBBBBBB" }

    // MARK: - The desk

    func testTheCodeWorksInItsOwnBrowserAndOnlyWhileTheMacShowsIt() throws {
        let desk = desk()
        XCTAssertTrue(desk.ask(browserHash: "mine", label: "Chrome on Mac", address: "192.0.2.8"))
        XCTAssertTrue(desk.ask(browserHash: "mine", label: "Chrome on Mac", address: "192.0.2.8"))
        XCTAssertTrue(desk.ask(browserHash: "other", label: "Safari", address: "198.51.100.1"))
        XCTAssertEqual(desk.waiting().count, 2)
        let window = desk.open()
        let code = try XCTUnwrap(desk.shown(in: window).first).code
        XCTAssertEqual(desk.submit(browserHash: "other", typed: code), .wrong)
        desk.close(window)
        XCTAssertEqual(desk.shown(in: window), [])
        XCTAssertEqual(desk.submit(browserHash: "mine", typed: code), .wrong)
        _ = desk.open()
        XCTAssertEqual(desk.submit(browserHash: "mine", typed: ApprovalCode.display(code)), .matched(browser: "Chrome on Mac"))
        XCTAssertEqual(desk.submit(browserHash: "mine", typed: code), .none, "a code works once")
        XCTAssertEqual(desk.waiting().map(\.browser), ["Safari"])
    }

    func testARequestEndsAfterFiveWrongCodesFiveMinutesOrARefusal() throws {
        let desk = desk()
        for browser in ["a", "b", "c"] {
            XCTAssertTrue(desk.ask(browserHash: browser, label: browser, address: "192.0.2." + browser))
        }
        let window = desk.open()
        let code = try XCTUnwrap(desk.shown(in: window).first).code
        for _ in 0..<4 { XCTAssertEqual(desk.submit(browserHash: "a", typed: wrong(code)), .wrong) }
        XCTAssertEqual(desk.submit(browserHash: "a", typed: wrong(code)), .over)
        XCTAssertEqual(desk.submit(browserHash: "a", typed: code), .over)
        let refused = try XCTUnwrap(desk.waiting().first { $0.browser == "b" }).id
        XCTAssertTrue(desk.refuse(refused))
        XCTAssertFalse(desk.refuse(refused))
        XCTAssertEqual(desk.standing(of: "b"), .over)
        XCTAssertEqual(desk.standing(of: "c"), .waiting)
        clock.move(TimeInterval(TimingConstants.oauthApprovalLifetimeSeconds))
        XCTAssertTrue(desk.tick())
        XCTAssertEqual(desk.standing(of: "c"), .over)
        XCTAssertEqual(desk.standing(of: "never asked"), .none)
    }

    func testFewerPartiesThanPlacesCannotKeepTheOwnerOut() {
        let desk = desk()
        for index in 0..<50 { _ = desk.ask(browserHash: "flood\(index)", label: "x", address: "192.0.2.1") }
        XCTAssertEqual(desk.waiting().count, TimingConstants.oauthApprovalMaxPendingPerAddress)
        // Ten parties for sixteen places: some hold a second one, which the owner can take.
        for index in 0..<50 { _ = desk.ask(browserHash: "far\(index)", label: "x", address: "198.51.100.\(index % 10)") }
        XCTAssertEqual(desk.waiting().count, TimingConstants.oauthApprovalMaxPending)
        XCTAssertTrue(desk.ask(browserHash: "mine", label: "mine", address: "203.0.113.8"))
        XCTAssertEqual(desk.waiting().last?.browser, "mine")
    }

    // MARK: - The browsers signed in

    func testASignInLastsThirtyDaysUnusedAndAHundredAndEightyInAll() throws {
        let store = store()
        let (unused, used) = (try store.signIn(label: "Safari on iPad"), try store.signIn(label: "Chrome on Mac"))
        XCTAssertNotEqual(unused, used)
        clock.move(29 * Self.day)
        XCTAssertEqual(store.browser(presenting: used)?.label, "Chrome on Mac")
        XCTAssertNil(store.browser(presenting: "stranger"))
        clock.move(Self.day)
        XCTAssertNil(store.browser(presenting: unused))
        XCTAssertEqual(self.store().all().map(\.label), ["Chrome on Mac"], "the use was saved")
        for _ in 0..<7 {
            clock.move(20 * Self.day)
            XCTAssertNotNil(store.browser(presenting: used))
        }
        clock.move(10 * Self.day)
        XCTAssertNil(store.browser(presenting: used), "180 days in all, however often it is used")
    }

    func testSigningOutEndsOneBrowserAtOnceAlsoWhenAnotherProcessDoesIt() throws {
        let serve = store()
        let (one, two) = (try serve.signIn(label: "one"), try serve.signIn(label: "two"))
        let id = try XCTUnwrap(serve.browser(presenting: one)).id
        try store().signOut(id)
        serve.noticeExternalChanges()
        XCTAssertNil(serve.browser(presenting: one))
        XCTAssertNotNil(serve.browser(presenting: two))
        try serve.signOutAll()
        XCTAssertNil(serve.browser(presenting: two))
        XCTAssertEqual(store().all(), [])
    }

    func testASignOutThatCannotBeSavedSignsEveryoneOutAndOneThatCannotBeRemovedHolds() throws {
        let store = store()
        let (one, two) = (try store.signIn(label: "one"), try store.signIn(label: "two"))
        let first = try XCTUnwrap(store.browser(presenting: one)).id
        try directory.setWritable(false)
        XCTAssertThrowsError(try store.signOut(first))
        XCTAssertNil(store.browser(presenting: one))
        XCTAssertNotNil(store.browser(presenting: two))
        try directory.setWritable(true)
        try directory.setWrites(of: SharingStateFile.browsersFileName, possible: false)
        let second = try XCTUnwrap(store.browser(presenting: two)).id
        try store.signOut(second)
        XCTAssertEqual(self.store().all(), [])
    }

    func testABrokenFileSignsEveryoneOut() throws {
        let store = store()
        let cookie = try store.signIn(label: "one")
        let path = directory.file(SharingStateFile.browsersFileName)
        XCTAssertFalse(try String(contentsOfFile: path, encoding: .utf8).contains(cookie))
        try PrivateFile.replace(path: path, data: Data("{".utf8))
        store.noticeExternalChanges()
        XCTAssertNil(store.browser(presenting: cookie))
        XCTAssertNotNil(store.browser(presenting: try store.signIn(label: "again")))
    }

    func testTheNumberOfSignedInBrowsersIsLimited() throws {
        let store = store()
        for index in 0...TimingConstants.sharingMaxSignedInBrowsers {
            clock.move(1)
            _ = try store.signIn(label: "\(index)")
        }
        XCTAssertEqual(store.all().count, TimingConstants.sharingMaxSignedInBrowsers)
        XCTAssertFalse(store.all().contains { $0.label == "0" })
    }

    func testEveryUseOfABrowserIsShownThoughNotEachIsSaved() throws {
        let store = store()
        let cookie = try store.signIn(label: "Chrome")
        clock.move(600)
        XCTAssertNotNil(store.browser(presenting: cookie))
        XCTAssertEqual(store.all().first?.lastUsedAt, clock.now)
        XCTAssertNotEqual(self.store().all().first?.lastUsedAt, clock.now, "not written so soon")
        _ = try store.signIn(label: "Safari")
        XCTAssertEqual(self.store().all().last?.lastUsedAt ?? .distantPast, store.all().last?.lastUsedAt)
        clock.move(TimeInterval(TimingConstants.sharingSignInUseSavedSeconds))
        XCTAssertNotNil(store.browser(presenting: cookie))
        XCTAssertEqual(self.store().all().first?.lastUsedAt, clock.now)
    }
}
