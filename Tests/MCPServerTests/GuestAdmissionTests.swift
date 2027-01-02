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
// ABOUTME: Tests the way in for a guest: Continue, the mark and the code, and every way it can go wrong.
// ABOUTME: Runs the real engine, desk, registry and log; only the clock and the connections are the test's.

import HelperLib
import XCTest
@testable import mirroir_mcp

final class GuestAdmissionTests: XCTestCase {

    private let clock = SharingClock()
    private let directory = SharingDirectory()
    private let connections = StandInConnections()
    private var engine: SharingEngine!

    override func setUpWithError() throws { engine = try makeEngine() }

    override func tearDownWithError() throws { try directory.remove() }

    private func makeEngine() throws -> SharingEngine {
        let clock = clock
        let uptime = { @Sendable in clock.now.timeIntervalSince1970 }
        let engine = SharingEngine(
            registry: try ShareRegistry(directory: directory.path, reloadInterval: 0, now: { clock.now }, uptime: uptime),
            log: ShareLog(directory: directory.path, isServe: true, retentionDays: 14, now: { clock.now }),
            desk: GuestAdmissionDesk(now: { clock.now }, uptime: uptime), now: { clock.now }, cutWait: 0.05)
        engine.watch(connections)
        return engine
    }

    private func share(_ name: String = "Priya") throws -> (id: ShareID, token: String) {
        let made = try engine.share(with: name, lasting: 2 * 86_400)
        return (made.share.id, made.token)
    }

    @discardableResult
    private func ask(_ token: String, from browser: String = "priya") -> GuestStanding {
        engine.ask(link: token, browser: browser, label: "Firefox on Windows", address: "192.0.2.61")
    }

    private func type(_ code: String, in browser: String = "priya") -> SharingEngine.CodeAnswer {
        engine.submit(browser: browser, typed: code, label: "Firefox on Windows", address: "192.0.2.61")
    }

    private func wrong(_ code: String) -> String { code == "000000" ? "000001" : "000000" }

    private func events(_ id: ShareID) -> [ShareEvent.Kind] { engine.log.record(id)?.events.map(\.kind) ?? [] }

    private func listed(_ id: ShareID) throws -> SharedWith {
        try XCTUnwrap(engine.list().shares.first { $0.id == id })
    }

    // MARK: - In

    func testTheCodeTheOwnerReadsOutLetsTheBrowserIn() throws {
        let priya = try share()
        guard case .waiting(let mark, false) = ask(priya.token) else { return XCTFail("it must wait") }
        let window = engine.desk.open(priya.id)
        let shown = try XCTUnwrap(engine.desk.shown(in: window))
        XCTAssertEqual(shown.mark, mark)
        XCTAssertEqual(try listed(priya.id).waiting, shown.waiting)
        guard case .letIn(let cookie) = type(GuestCode.display(shown.code)) else { return XCTFail("the code is right") }
        guard case .guest(let guest, "Priya", _) = engine.visitor(presenting: cookie) else {
            return XCTFail("the cookie is the one let in")
        }
        XCTAssertTrue(engine.watcher(for: guest, from: nil, page: nil).mayWatch())
        XCTAssertEqual(engine.visitor(presenting: "priya"), .unknown, "the waiting cookie opens nothing")
        XCTAssertNil(engine.desk.shown(in: window))
        XCTAssertEqual(ask(priya.token, from: "another"), .none, "the link is spent")
        XCTAssertEqual(try listed(priya.id).browser, "Firefox on Windows")
    }

    func testARightCodeWithNoWindowOpenLetsNobodyInAndCountsAsWrong() throws {
        let priya = try share()
        ask(priya.token)
        let window = engine.desk.open(priya.id)
        let code = try XCTUnwrap(engine.desk.shown(in: window)).code
        engine.desk.close(window)
        guard case .standing(.waiting(_, wrongCode: true)) = type(code) else { return XCTFail("nobody reads it out") }
        let (one, two) = (engine.desk.open(priya.id), engine.desk.open(priya.id))
        engine.desk.close(one)
        XCTAssertNil(engine.desk.shown(in: one), "a closed window shows no code")
        XCTAssertNotNil(engine.desk.shown(in: two))
        guard case .letIn = type(code) else { return XCTFail("the other window is still open") }
    }

    func testAWindowForOneShareOpensNoOther() throws {
        let (priya, robin) = (try share(), try share("Robin"))
        ask(priya.token)
        ask(robin.token, from: "robin")
        let robins = engine.desk.open(robin.id)
        let priyas = engine.desk.open(priya.id)
        let code = try XCTUnwrap(engine.desk.shown(in: priyas)).code
        engine.desk.close(priyas)
        guard case .standing = type(code) else { return XCTFail("only Robin's window is open") }
        XCTAssertEqual(engine.desk.shown(in: robins)?.wrongCodes, 0)
    }

    // MARK: - Continue

    func testTheSameBrowserTwiceIsOneRequest() throws {
        let priya = try share()
        let first = ask(priya.token)
        XCTAssertEqual(ask(priya.token), first)
        XCTAssertEqual(events(priya.id).filter { $0 == .linkOpened }.count, 1)
    }

    func testASecondBrowserCancelsBothAndTheLinkAndTheShareStays() throws {
        let priya = try share()
        ask(priya.token)
        let window = engine.desk.open(priya.id)
        let code = try XCTUnwrap(engine.desk.shown(in: window)).code
        XCTAssertEqual(ask(priya.token, from: "somebody"), .twoBrowsers)
        XCTAssertEqual(type(code), .standing(.twoBrowsers), "the first learns it at its next press")
        XCTAssertEqual(engine.standing(ofWaiting: "somebody"), .twoBrowsers)
        XCTAssertNil(engine.desk.shown(in: window))
        XCTAssertEqual(ask(priya.token, from: "third"), .none)
        let row = try listed(priya.id)
        XCTAssertTrue(row.needsNewLink)
        guard case .twoBrowsers(let seen) = row.trouble else { return XCTFail("the owner is told") }
        XCTAssertEqual(seen.count, 2)
        XCTAssertEqual(try makeEngine().list().shares.first?.link, SharedWith.Link.none, "also after a restart")
        let again = try engine.newLink(for: priya.id)
        XCTAssertNil(try listed(priya.id).trouble)
        guard case .waiting = ask(again.token) else { return XCTFail("the new link works") }
    }

    func testFiveWrongCodesCancelTheLinkEvenWhenTheRequestWasMadeAgain() throws {
        let (priya, robin) = (try share(), try share("Robin"))
        ask(priya.token)
        ask(robin.token, from: "robin")
        var window = engine.desk.open(priya.id)
        let code = try XCTUnwrap(engine.desk.shown(in: window)).code
        for _ in 0..<3 { _ = type(wrong(code)) }
        clock.move(TimeInterval(TimingConstants.sharingRequestLifetimeSeconds))
        ask(priya.token)
        ask(robin.token, from: "robin")
        window = engine.desk.open(priya.id)
        let fresh = try XCTUnwrap(engine.desk.shown(in: window))
        XCTAssertEqual(fresh.wrongCodes, 3, "asking again brings no fresh tries")
        guard case .standing(.waiting) = type(wrong(fresh.code)) else { return XCTFail("four") }
        XCTAssertEqual(type(wrong(fresh.code)), .standing(.tooManyWrongCodes))
        XCTAssertEqual(type(fresh.code), .standing(.tooManyWrongCodes))
        XCTAssertEqual(try listed(priya.id).trouble, .tooManyWrongCodes)
        XCTAssertEqual(try listed(priya.id).figures.refused, 5)
        XCTAssertEqual(try listed(robin.id).figures.refused, 0, "another share is untouched")
        XCTAssertNotNil(try listed(robin.id).waiting)
    }

    func testARequestThatWaitedTooLongAsksAgainAtTheNextPressOnly() throws {
        let priya = try share()
        guard case .waiting(let mark, _) = ask(priya.token) else { return XCTFail("it must wait") }
        clock.move(TimeInterval(TimingConstants.sharingRequestLifetimeSeconds))
        engine.tick()
        XCTAssertNil(try listed(priya.id).waiting)
        for _ in 0..<5 { XCTAssertEqual(engine.standing(ofWaiting: "priya"), .asleep) }
        XCTAssertNil(try listed(priya.id).waiting, "loading the page asks nothing")
        guard case .standing(.waiting(let next, wrongCode: false)) = type("") else { return XCTFail("Continue asks again") }
        XCTAssertNotNil(try listed(priya.id).waiting)
        XCTAssertEqual(try listed(priya.id).figures.refused, 0)
        XCTAssertFalse(mark.isEmpty || next.isEmpty)
        clock.move(86_400)
        engine.tick()
        XCTAssertEqual(type(""), .standing(.none), "the link itself is now too old")
    }

    func testABrowserThatAsksForAnotherShareStopsWaitingForTheFirst() throws {
        let (priya, robin) = (try share(), try share("Robin"))
        ask(priya.token)
        ask(robin.token)
        XCTAssertNil(try listed(priya.id).waiting)
        XCTAssertNotNil(try listed(robin.id).waiting)
        XCTAssertEqual(try listed(priya.id).link, .usable(until: clock.now + 86_400), "its link still works")
    }

    // MARK: - Refuse

    func testRefuseCarriesItsRequestAndTouchesNoLaterOne() throws {
        let (priya, robin) = (try share(), try share("Robin"))
        ask(priya.token)
        ask(robin.token, from: "robin")
        let old = try XCTUnwrap(listed(priya.id).waiting).id
        let again = try engine.newLink(for: priya.id)
        XCTAssertEqual(engine.standing(ofWaiting: "priya"), .none)
        ask(again.token)
        XCTAssertFalse(engine.refuse(old))
        let current = try XCTUnwrap(listed(priya.id).waiting)
        XCTAssertTrue(engine.refuse(current.id))
        XCTAssertEqual(engine.standing(ofWaiting: "priya"), .none, "the page is not told it was refused")
        XCTAssertEqual(try listed(priya.id).trouble, .refused)
        XCTAssertEqual(ask(again.token), .none)
        XCTAssertNotNil(try listed(robin.id).waiting)
    }

    // MARK: - The end

    func testStopAllDuringAnAdmissionLetsNobodyIn() throws {
        let priya = try share()
        ask(priya.token)
        let window = engine.desk.open(priya.id)
        let code = try XCTUnwrap(engine.desk.shown(in: window)).code
        // The code was accepted; everything is stopped before the admission is saved.
        guard case .matched(let id, let link, let label) = engine.desk.submit(
            browserHash: OAuthSecret.hash("priya"), typed: code) else { return XCTFail("the code is right") }
        _ = engine.endAll(from: .mac)
        XCTAssertThrowsError(try engine.admit(browserHash: "new", label: label, link: link, to: id))
        XCTAssertEqual(ask(priya.token), .none)
        XCTAssertEqual(try makeEngine().list().shares, [])
    }

    func testAfterTheEndTheBrowserIsKnownForFourteenDaysAndTheLinkIsCounted() throws {
        let priya = try share()
        let cookie = try letIn(priya)
        _ = engine.end(priya.id, from: .mac)
        XCTAssertEqual(engine.visitor(presenting: cookie), .ended(priya.id))
        XCTAssertEqual(engine.share(ofLink: priya.token), priya.id)
        XCTAssertEqual(ask(priya.token), .none)
        XCTAssertEqual(engine.list().ended.first?.figures.refused, 1)
        XCTAssertEqual(engine.visitor(presenting: "stranger"), .unknown)
        XCTAssertEqual(engine.visitor(presenting: nil), .unknown)
        clock.move(14 * 86_400 + 1)
        engine.tick()
        XCTAssertEqual(engine.visitor(presenting: cookie), .unknown)
    }

    func testOneBrowserInTwoSharesEndsInEachApart() throws {
        let (priya, robin) = (try share(), try share("Robin"))
        let (first, second) = (try letIn(priya), try letIn(robin))
        XCTAssertNotEqual(first, second)
        _ = engine.end(robin.id, from: .mac)
        XCTAssertEqual(engine.visitor(presenting: second), .ended(robin.id))
        guard case .guest(let guest, _, _) = engine.visitor(presenting: first) else { return XCTFail("Priya's goes on") }
        XCTAssertEqual(guest.share, priya.id)
    }

    func testABrowserReplacedByAnotherIsUnknownAndNotToldOfAnEnd() throws {
        let priya = try share()
        let first = try letIn(priya)
        let again = try engine.newLink(for: priya.id)
        let second = try letIn((priya.id, again.token), browser: "phone")
        XCTAssertEqual(engine.visitor(presenting: first), .unknown)
        guard case .guest = engine.visitor(presenting: second) else { return XCTFail("the second is in") }
    }

    private func letIn(_ share: (id: ShareID, token: String), browser: String = "priya") throws -> String {
        ask(share.token, from: browser)
        let window = engine.desk.open(share.id)
        defer { engine.desk.close(window) }
        guard case .letIn(let cookie) = type(try XCTUnwrap(engine.desk.shown(in: window)).code, in: browser) else {
            throw ShareRules.Refusal.linkNotUsable
        }
        return cookie
    }

    // MARK: - What leaves

    func testNoCodeMarkOrCookieIsInTheListOrInAFile() throws {
        let priya = try share()
        ask(priya.token)
        let window = engine.desk.open(priya.id)
        let shown = try XCTUnwrap(engine.desk.shown(in: window))
        let list = String(decoding: try JSONEncoder().encode(engine.list()), as: UTF8.self)
        XCTAssertFalse(list.contains(shown.code))
        XCTAssertFalse(list.contains(OAuthSecret.hash(priya.token)))
        guard case .letIn(let cookie) = type(shown.code) else { return XCTFail("the code is right") }
        engine.log.save()
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) {
            let text = try String(contentsOfFile: directory.file(name), encoding: .utf8)
            for secret in [shown.code, cookie, priya.token] { XCTAssertFalse(text.contains(secret), name) }
        }
    }
}
