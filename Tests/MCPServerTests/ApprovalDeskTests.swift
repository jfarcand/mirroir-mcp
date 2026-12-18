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
// ABOUTME: Tests for the approval desk: nothing is stored unless someone waits, a request's own code from its own browser
// ABOUTME: approves it once while the owner waits, wrong codes are counted per request, and the limits.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class ApprovalDeskTests: XCTestCase {

    private var harness = ApprovalDeskHarness()
    private var desk: ApprovalDesk { harness.desk }
    private let maxTries = TimingConstants.oauthApprovalMaxWrongCodes

    override func setUp() {
        harness = ApprovalDeskHarness()
    }

    /// A code that is not `code`: its letters shifted by one in the alphabet.
    private func wrong(_ code: String) -> String {
        String(code.map { letter in
            guard let index = ApprovalCode.alphabet.firstIndex(of: letter) else { return letter }
            return ApprovalCode.alphabet[(index + 1) % ApprovalCode.alphabet.count]
        })
    }

    private func isRefused(_ outcome: ApprovalDesk.Outcome) -> Bool {
        if case .refused = outcome { return true }
        return false
    }

    // MARK: - The wait

    func testAuthorizeStoresTheRequestWhenNobodyWaits() throws {
        let handle = try harness.open()
        let waiter = try harness.enter()
        XCTAssertEqual(desk.owner.pending().count, 1, "the request asked before the wait is listed")
        XCTAssertEqual(harness.triesLeft(handle), maxTries)
        desk.owner.leave(waiter)
    }

    func testARequestOpensWhileSomeoneWaitsAndTheMacListsItsCode() throws {
        harness.bytes.script(["WDJBMJKL"])
        _ = try harness.enter()
        let handle = try harness.open()
        let listed = desk.owner.pending()
        XCTAssertEqual(listed.map(\.clientName), ["Example App"])
        XCTAssertEqual(listed.map(\.address), [ApprovalDeskHarness.peer.host])
        XCTAssertEqual(listed.map(\.code), ["WDJB-MJKL"], "eight letters in two groups")
        XCTAssertEqual(harness.triesLeft(handle), maxTries)
    }

    func testOnlyOneWaiterAtATime() throws {
        let first = try harness.enter()
        XCTAssertEqual(desk.owner.enter(), .busy)
        desk.owner.leave(first)
        _ = try harness.enter()
    }

    func testWhenTheWaiterLeavesItsCodesApproveNothingAndTheRequestsStay() throws {
        let waiter = try harness.enter()
        let handle = try harness.open()
        let code = try harness.code(of: handle)
        desk.owner.leave(waiter)
        guard case .wrongCode = desk.browser.submit(handle: handle, typed: code) else {
            return XCTFail("its code approves nothing once the wait ended")
        }
        XCTAssertEqual(harness.triesLeft(handle), maxTries - 1)
        _ = try harness.enter()
        XCTAssertEqual(desk.owner.pending().count, 1)
    }

    func testAWaiterThatLeftCannotEndTheNextOnesWait() throws {
        let first = try harness.enter()
        desk.owner.leave(first)
        _ = try harness.enter()
        let handle = try harness.open()
        desk.owner.leave(first)
        XCTAssertEqual(desk.owner.refuseAll(as: first), .timeLimit)
        XCTAssertEqual(harness.triesLeft(handle), maxTries, "the request still waits")
    }

    func testRefusingOneCodeRefusesThatRequestAloneAndTheWaitGoesOn() throws {
        harness.bytes.script(["WDJBMJKL", "XRTKLMNP"])
        let waiter = try harness.enter()
        let refused = try harness.open(from: "198.51.100.1")
        let kept = try harness.open(from: "198.51.100.2")
        XCTAssertTrue(desk.owner.refuse(code: "WDJB-MJKL", as: waiter))
        guard case .refused = desk.browser.outcome(handle: refused) else { return XCTFail("not refused") }
        XCTAssertEqual(desk.owner.pending().count, 1, "the other request still waits")
        XCTAssertEqual(desk.browser.submit(handle: kept, typed: try harness.code(of: kept)), .answered,
                       "the wait went on, so the other code still approves")
    }

    func testRefusingACodeNoRequestShowsChangesNothing() throws {
        let stale = try harness.enter()
        desk.owner.leave(stale)
        let waiter = try harness.enter()
        let handle = try harness.open()
        XCTAssertFalse(desk.owner.refuse(code: "AAAA-AAAA", as: waiter))
        XCTAssertFalse(desk.owner.refuse(code: try harness.code(of: handle), as: stale), "only the owner who waits refuses")
        XCTAssertEqual(desk.owner.pending().count, 1)
    }

    func testTheWaitEndsByItselfAfterItsTime() throws {
        _ = try harness.enter()
        harness.clock.advance(TimeInterval(TimingConstants.oauthApprovalWaitSeconds) - 1)
        let handle = try harness.open()
        let code = try harness.code(of: handle)
        harness.clock.advance(1)
        guard case .wrongCode = desk.browser.submit(handle: handle, typed: code) else {
            return XCTFail("its code approves nothing once the wait ended")
        }
        XCTAssertEqual(desk.owner.enter() == .busy, false, "the wait is over")
    }

    // MARK: - Places

    func testWhenEveryAddressHoldsOnePlaceANewcomerIsRefused() throws {
        _ = try harness.enter()
        for index in 1...TimingConstants.oauthApprovalMaxPending {
            _ = try harness.open(from: "198.51.100.\(index)")
        }
        XCTAssertEqual(desk.browser.open(try ApprovalDeskHarness.request(), peer: PeerAddress(host: "198.51.100.99")),
                       .full)
        XCTAssertEqual(desk.owner.pending().count, TimingConstants.oauthApprovalMaxPending)
    }

    func testAnAddressPastItsPlacesIsRefusedAndReplacesNothing() throws {
        _ = try harness.enter()
        let first = try harness.open()
        harness.clock.advance(1)
        let second = try harness.open()
        harness.clock.advance(1)
        XCTAssertEqual(desk.browser.open(try ApprovalDeskHarness.request(), peer: ApprovalDeskHarness.peer), .full)
        XCTAssertNotNil(harness.triesLeft(first), "the oldest request still waits")
        XCTAssertNotNil(harness.triesLeft(second))
        XCTAssertEqual(desk.owner.pending().count, TimingConstants.oauthApprovalMaxPendingPerAddress)
        XCTAssertEqual(harness.log.lines.last, "approval: no place left for a request from \(ApprovalDeskHarness.peer.host)")
    }

    func testWithTheDeskFullAnAddressHoldingAFairShareReplacesNothingNotEvenItsOwn() throws {
        _ = try harness.enter()
        var waiting: [String] = []
        for index in 1...(TimingConstants.oauthApprovalMaxPending - 1) {
            waiting.append(try harness.open(from: "198.51.100.\(index)"))
        }
        waiting.append(try harness.open())
        XCTAssertEqual(desk.browser.open(try ApprovalDeskHarness.request(), peer: ApprovalDeskHarness.peer), .full,
                       "an address that holds one place gets no second one in a full desk")
        for handle in waiting {
            XCTAssertNotNil(harness.triesLeft(handle))
        }
    }

    func testAnIPv6HostCountsAsItsSlash48() throws {
        _ = try harness.enter()
        let first = try harness.open(from: "2001:db8:1:2::1")
        _ = try harness.open(from: "2001:db8:1:3::2")
        XCTAssertEqual(desk.browser.open(try ApprovalDeskHarness.request(),
                                         peer: PeerAddress(host: "2001:db8:1:ffff::3")), .full,
                       "three /64s of one /48 share its two places")
        XCTAssertNotNil(harness.triesLeft(first))
        _ = try harness.open(from: "2001:db8:2::1")
        XCTAssertEqual(desk.owner.pending().count, 3)
    }

    // MARK: - The browser that opened a request

    func testOnlyTheBrowserThatOpenedARequestSeesItSendsItsCodeAndCollectsItsAnswer() throws {
        _ = try harness.enter()
        let other = String(repeating: "o", count: ApprovalCookie.valueLength)
        let handle = try harness.open()
        let code = try harness.code(of: handle)
        XCTAssertEqual(desk.browser.outcome(handle: handle, browser: other), .gone)
        XCTAssertEqual(desk.browser.outcome(handle: handle, browser: ""), .gone)
        for typed in [code, wrong(code)] {
            XCTAssertEqual(desk.browser.submit(handle: handle, browser: other, typed: typed), .gone,
                           "another browser's code is neither taken nor counted")
        }
        XCTAssertEqual(harness.triesLeft(handle), maxTries)
        XCTAssertEqual(desk.browser.submit(handle: handle, typed: code), .answered)
        XCTAssertEqual(desk.browser.outcome(handle: handle, browser: other), .gone)
        guard case .approved = desk.browser.outcome(handle: handle) else {
            return XCTFail("another browser's question took the answer away")
        }
        XCTAssertEqual(desk.browser.outcome(handle: handle), .gone, "the answer is handed out once")
    }

    // MARK: - Codes

    func testTheCodeOfOneRequestDoesNotApproveAnother() throws {
        _ = try harness.enter()
        let first = try harness.open(try ApprovalDeskHarness.request(name: "First"), from: "198.51.100.1")
        let second = try harness.open(try ApprovalDeskHarness.request(name: "Second"), from: "198.51.100.2")
        let third = try harness.open(try ApprovalDeskHarness.request(name: "Third"), from: "198.51.100.3")
        let code = try harness.code(of: second)
        XCTAssertNotEqual(code, try harness.code(of: first))
        guard case .wrongCode = desk.browser.submit(handle: first, typed: code) else {
            return XCTFail("the second request's code was taken on the first's page")
        }
        XCTAssertEqual(desk.browser.submit(handle: second, typed: code), .answered)
        guard case .approved(let request) = desk.browser.outcome(handle: second) else {
            return XCTFail("the request whose code was typed is not approved")
        }
        XCTAssertEqual(request.client.name, "Second")
        XCTAssertTrue(isRefused(desk.browser.outcome(handle: first)), "another request's approval refuses the rest")
        XCTAssertTrue(isRefused(desk.browser.outcome(handle: third)))
    }

    func testACodeApprovesOnceAndEndsTheWait() throws {
        let waiter = try harness.enter()
        let handle = try harness.open()
        let code = try harness.code(of: handle)
        XCTAssertEqual(desk.browser.submit(handle: handle, typed: code), .answered)
        XCTAssertEqual(desk.owner.refuseAll(as: waiter), .timeLimit, "the approval ended the wait")
        XCTAssertEqual(desk.browser.submit(handle: handle, typed: code), .answered, "sent again, it changes nothing")
        guard case .approved = desk.browser.outcome(handle: handle) else { return XCTFail("not approved") }
        XCTAssertEqual(desk.browser.outcome(handle: handle), .gone, "the answer is handed out once")
        XCTAssertEqual(desk.browser.submit(handle: handle, typed: code), .gone)
    }

    func testATypedCodeIsReadWithoutCaseSpacesOrHyphen() throws {
        harness.bytes.script(["WDJBMJKL"])
        _ = try harness.enter()
        let handle = try harness.open()
        XCTAssertEqual(desk.browser.submit(handle: handle, typed: " wdjb - mjkl "), .answered)
        guard case .approved = desk.browser.outcome(handle: handle) else { return XCTFail("not approved") }
    }

    func testTwoPendingRequestsNeverShareACode() throws {
        _ = try harness.enter()
        harness.bytes.script(["WDJBMJKL", "WDJBMJKL", "WDJBMJKL", "XRTKLMNP"])
        let first = try harness.open(from: "198.51.100.1")
        let second = try harness.open(from: "198.51.100.2")
        XCTAssertEqual(try harness.code(of: first), "WDJB-MJKL")
        XCTAssertEqual(try harness.code(of: second), "XRTK-LMNP", "a code another waiting request has is drawn again")
    }

    func testAHandleShowsItsOwnRequestOnly() throws {
        _ = try harness.enter()
        let first = try harness.open(try ApprovalDeskHarness.request(name: "First"), from: "198.51.100.1")
        let second = try harness.open(try ApprovalDeskHarness.request(name: "Second"), from: "198.51.100.2")
        XCTAssertNotEqual(first, second)
        XCTAssertGreaterThanOrEqual(first.count, 43, "32 random bytes in base64url")
        guard case .pending(let request, _) = desk.browser.outcome(handle: first) else {
            return XCTFail("not waiting")
        }
        XCTAssertEqual(request.client.name, "First")
        for stranger in ["", "x", String(first.dropLast()), first + "A", try harness.code(of: first)] {
            XCTAssertEqual(desk.browser.outcome(handle: stranger), .gone, stranger)
            XCTAssertEqual(desk.browser.submit(handle: stranger, typed: try harness.code(of: first)), .gone, stranger)
        }
        XCTAssertEqual(harness.triesLeft(first), maxTries)
    }

    func testWrongCodesAreCountedPerRequestAndTheLastOneRefusesIt() throws {
        _ = try harness.enter()
        let guessed = try harness.open(from: "198.51.100.1")
        let other = try harness.open(from: "198.51.100.2")
        let code = try harness.code(of: guessed)
        for left in stride(from: maxTries - 1, to: 0, by: -1) {
            guard case .wrongCode(_, let triesLeft) = desk.browser.submit(handle: guessed, typed: wrong(code)) else {
                return XCTFail("a wrong code was not counted")
            }
            XCTAssertEqual(triesLeft, left)
        }
        XCTAssertEqual(desk.browser.submit(handle: guessed, typed: "not a code at all"), .answered)
        XCTAssertTrue(isRefused(desk.browser.outcome(handle: guessed)))
        XCTAssertEqual(harness.triesLeft(other), maxTries, "another request's tries are its own")
        XCTAssertEqual(desk.owner.pending().count, 1, "the wait goes on for the other request")
        XCTAssertEqual(desk.browser.submit(handle: guessed, typed: code), .gone,
                       "its refusal was collected, and its code is no use now")
        XCTAssertEqual(desk.browser.outcome(handle: guessed), .gone)
        XCTAssertEqual(desk.owner.pending().count, 1)
    }

    func testLoadingThePageCountsNoWrongCode() throws {
        _ = try harness.enter()
        let handle = try harness.open()
        for index in 0..<20 {
            _ = desk.browser.outcome(handle: "guess-\(index)")
            _ = desk.browser.outcome(handle: handle)
            _ = desk.browser.submit(handle: "guess-\(index)", typed: "ZZZZZZZZ")
            // Two addresses that hold their share by then: no newcomer takes this request's place.
            _ = desk.browser.open(try ApprovalDeskHarness.request(), peer: PeerAddress(host: "198.51.100.\(index % 2)"))
        }
        XCTAssertEqual(harness.triesLeft(handle), maxTries)
    }

    // MARK: - Lifetimes

    func testAWaitingRequestIsRefusedAfterFiveMinutes() throws {
        _ = try harness.enter()
        let handle = try harness.open()
        let code = try harness.code(of: handle)
        harness.clock.advance(TimeInterval(TimingConstants.oauthApprovalLifetimeSeconds) - 1)
        XCTAssertEqual(harness.triesLeft(handle), maxTries)
        harness.clock.advance(1)
        XCTAssertEqual(desk.browser.submit(handle: handle, typed: code), .answered)
        XCTAssertTrue(isRefused(desk.browser.outcome(handle: handle)), "a request that ran out of time is refused")
        XCTAssertEqual(desk.owner.pending(), [])
    }

    func testAnApprovedRequestWaitsForItsPageAfterTheWaitEnded() throws {
        _ = try harness.enter()
        let handle = try harness.open()
        XCTAssertEqual(desk.browser.submit(handle: handle, typed: try harness.code(of: handle)), .answered)
        XCTAssertEqual(desk.owner.enter() == .busy, false, "one approval ends the wait")
        harness.clock.advance(TimeInterval(TimingConstants.oauthApprovalCollectApprovedSeconds) - 1)
        guard case .approved = desk.browser.outcome(handle: handle) else { return XCTFail("not approved") }
    }

    func testAnAnswerIsGoneAfterItsCollectTime() throws {
        _ = try harness.enter()
        let approved = try harness.open(from: "198.51.100.1")
        _ = desk.browser.submit(handle: approved, typed: try harness.code(of: approved))
        let waiter = try harness.enter()
        let refused = try harness.open(from: "198.51.100.2")
        _ = desk.owner.refuseAll(as: waiter)
        harness.clock.advance(TimeInterval(TimingConstants.oauthApprovalCollectDroppedSeconds))
        XCTAssertEqual(desk.browser.outcome(handle: approved), .gone)
        XCTAssertEqual(desk.browser.outcome(handle: refused), .gone)
    }

    func testAnApprovedRequestIsNotAmongTheFive() throws {
        _ = try harness.enter()
        let approved = try harness.open(from: "198.51.100.50")
        _ = desk.browser.submit(handle: approved, typed: try harness.code(of: approved))
        _ = try harness.enter()
        for index in 1...TimingConstants.oauthApprovalMaxPending {
            _ = try harness.open(from: "198.51.100.\(index)")
        }
        XCTAssertEqual(desk.owner.pending().count, TimingConstants.oauthApprovalMaxPending)
        guard case .approved = desk.browser.outcome(handle: approved) else { return XCTFail("not approved") }
    }

    func testRefusingAnswersEveryWaitingRequestOnce() throws {
        let waiter = try harness.enter()
        let first = try harness.open(from: "198.51.100.1")
        let second = try harness.open(from: "198.51.100.2")
        XCTAssertEqual(desk.owner.refuseAll(as: waiter), .refused(count: 2))
        for handle in [first, second] {
            XCTAssertTrue(isRefused(desk.browser.outcome(handle: handle)))
            XCTAssertEqual(desk.browser.outcome(handle: handle), .gone)
        }
        XCTAssertEqual(desk.owner.enter() == .busy, false, "refusing ends the wait")
    }

    // MARK: - The hook and the log

    func testTheHookRunsOutsideTheLockOnEveryChange() throws {
        let changes = ApprovalTestLog()
        desk.owner.onChange { [desk] _ in changes.append("\(desk.owner.pending().count)") }
        let waiter = try harness.enter()
        _ = try harness.open(from: "198.51.100.1")
        _ = try harness.open(from: "198.51.100.2")
        _ = desk.owner.refuseAll(as: waiter)
        XCTAssertEqual(changes.lines, ["1", "2", "0"], "the hook can read the desk: it is not called under its lock")
    }

    func testAnApprovalIsToldToTheHookInsteadOfTheListItEmpties() throws {
        let changes = Collected<ApprovalDesk.Change>()
        desk.owner.onChange { changes.add($0) }
        let waiter = try harness.enter()
        let handle = try harness.open(from: "198.51.100.1")
        _ = try harness.open(from: "198.51.100.2")
        _ = desk.browser.submit(handle: handle, typed: try harness.code(of: handle))
        XCTAssertEqual(changes.values, [.list, .list,
                                        .approved(waiter, clientName: "Example App", nameIsVerified: false, returnsTo: "app.example.com", address: "198.51.100.1")])
    }

    func testNoLogLineHoldsACodeOrAHandle() throws {
        harness.bytes.script(["WDJBMJKL", "XRTKLMNP", "PQNSVHGF"])
        let waiter = try harness.enter()
        let first = try harness.open(from: "198.51.100.1")
        let second = try harness.open(from: "198.51.100.2")
        _ = desk.browser.submit(handle: first, typed: "ZZZZ-ZZZZ")
        _ = desk.browser.submit(handle: first, typed: "WDJB-MJKL")
        _ = desk.browser.outcome(handle: first)
        let next = try harness.enter()
        let third = try harness.open(from: "198.51.100.3")
        _ = desk.owner.refuseAll(as: next)
        desk.owner.leave(waiter)
        let lines = harness.log.lines
        XCTAssertGreaterThanOrEqual(lines.count, 6, "the desk records what happens")
        XCTAssertTrue(lines.contains { $0.contains("https://app.example.com/client.json") && $0.contains("198.51.100.1") })
        XCTAssertTrue(lines.contains { $0.contains("wrong code") })
        let secrets = ["WDJBMJKL", "WDJB-MJKL", "XRTKLMNP", "XRTK-LMNP", "PQNSVHGF", "PQNS-VHGF", "ZZZZZZZZ",
                       "ZZZZ-ZZZZ", first, second, third]
        for line in lines {
            for secret in secrets {
                XCTAssertFalse(line.lowercased().contains(secret.lowercased()), "a log line holds \(secret): \(line)")
            }
        }
    }
}
