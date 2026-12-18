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
// ABOUTME: The approval desk shares its places and its wrong codes per client address: no address ends another's request,
// ABOUTME: and a request is stored the same way whether or not the owner already waits on the Mac.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class ApprovalDeskFairnessTests: XCTestCase {

    private var harness = ApprovalDeskHarness()
    private var desk: ApprovalDesk { harness.desk }
    private let owner = "198.51.100.1"
    private let other = "203.0.113.9"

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

    /// Open requests from `host` and send wrong codes on their pages until
    /// the address may open none; returns how many wrong codes were counted.
    private func guessUntilRefused(from host: String) throws -> Int {
        var sent = 0
        for _ in 0..<(TimingConstants.oauthApprovalMaxWrongCodesPerAddress * 4) {
            guard case .opened(let handle) = desk.browser.open(try ApprovalDeskHarness.request(),
                                                                peer: PeerAddress(host: host)) else { break }
            let code = try harness.newestCode()
            while case .wrongCode = desk.browser.submit(handle: handle, typed: wrong(code)) { sent += 1 }
            sent += 1
        }
        return sent
    }

    // MARK: - Wrong codes, per party

    func testWrongCodesFromOneAddressNeverEndTheOwnersRequest() throws {
        _ = try harness.enter()
        let mine = try harness.open(from: owner)
        let sent = try guessUntilRefused(from: other)
        XCTAssertEqual(sent, TimingConstants.oauthApprovalMaxWrongCodesPerAddress,
                       "the address is stopped at its own limit")
        XCTAssertEqual(harness.triesLeft(mine), TimingConstants.oauthApprovalMaxWrongCodes,
                       "the owner's request still waits, with all its tries")
        XCTAssertEqual(desk.browser.submit(handle: mine, typed: try harness.code(of: mine)), .answered)
        guard case .approved = desk.browser.outcome(handle: mine) else { return XCTFail("approved") }
    }

    func testAnAddressAtItsWrongCodeLimitOpensNothingUntilItsWindowPasses() throws {
        _ = try harness.enter()
        _ = try guessUntilRefused(from: other)
        XCTAssertEqual(desk.browser.open(try ApprovalDeskHarness.request(), peer: PeerAddress(host: other)), .full)
        XCTAssertEqual(desk.owner.pending().filter { $0.address == other }, [], "its requests were refused")
        _ = try harness.open(from: owner)
        harness.clock.advance(TimeInterval(TimingConstants.oauthApprovalWrongCodeWindowSeconds))
        _ = try harness.enter()
        _ = try harness.open(from: other)
    }

    func testAnAddressAtItsWrongCodeLimitEvictsNothing() throws {
        _ = try harness.enter()
        _ = try guessUntilRefused(from: other)
        for index in 1...TimingConstants.oauthApprovalMaxPending {
            _ = try harness.open(from: "192.0.2.\(index)")
        }
        XCTAssertEqual(desk.browser.open(try ApprovalDeskHarness.request(), peer: PeerAddress(host: other)), .full)
        XCTAssertEqual(desk.owner.pending().count, TimingConstants.oauthApprovalMaxPending)
    }

    // MARK: - Places, shared fairly

    /// Fill every place left with one request from each of fresh addresses.
    private func fill(from prefix: String) throws -> [String] {
        var handles: [String] = []
        var index = 0
        while desk.owner.pending().count < TimingConstants.oauthApprovalMaxPending {
            index += 1
            handles.append(try harness.open(from: "\(prefix).\(index)"))
        }
        return handles
    }

    func testASolePlaceIsNeverGivenUpToRotatingAddresses() throws {
        let mine = try harness.open(from: owner)
        let others = try fill(from: "192.0.2")
        for index in 1...60 {
            XCTAssertEqual(desk.browser.open(try ApprovalDeskHarness.request(),
                                             peer: PeerAddress(host: "198.18.\(index).1")), .full)
        }
        XCTAssertNotNil(harness.triesLeft(mine), "the owner's request keeps its place")
        XCTAssertTrue(others.allSatisfy { harness.triesLeft($0) != nil })
    }

    func testASecondPlaceGoesToANewcomerNewestFirst() throws {
        let first = try harness.open(from: other)
        let second = try harness.open(from: other)
        _ = try fill(from: "192.0.2")
        let mine = try harness.open(from: owner)
        XCTAssertTrue(isRefused(desk.browser.outcome(handle: second)), "the busy address's newest request")
        XCTAssertNotNil(harness.triesLeft(first), "its first request keeps its place")
        XCTAssertNotNil(harness.triesLeft(mine))
        XCTAssertEqual(desk.browser.open(try ApprovalDeskHarness.request(), peer: PeerAddress(host: "198.18.0.1")),
                       .full, "no address holds a second place any more")
    }

    func testASecondPlaceListedOnTheMacStillGoesToANewcomer() throws {
        let first = try harness.open(from: other)
        let second = try harness.open(from: other)
        _ = try harness.enter()
        _ = desk.owner.pending()
        _ = try fill(from: "192.0.2")
        let mine = try harness.open(from: owner)
        XCTAssertTrue(isRefused(desk.browser.outcome(handle: second)), "a party's second place is given up, listed or not")
        XCTAssertNotNil(harness.triesLeft(first), "its only place is kept")
        XCTAssertNotNil(harness.triesLeft(mine))
    }

    func testAnAddressHoldingTwoPlacesTakesNoThird() throws {
        _ = try harness.open(from: other)
        _ = try harness.open(from: other)
        XCTAssertEqual(desk.browser.open(try ApprovalDeskHarness.request(), peer: PeerAddress(host: other)), .full)
    }

    // MARK: - Answers kept for their pages

    func testAnApprovalOutlivesTheCapOnRefusedAnswers() throws {
        _ = try harness.enter()
        let approved = try harness.open(from: owner)
        XCTAssertEqual(desk.browser.submit(handle: approved, typed: try harness.code(of: approved)), .answered)
        var refused: [String] = []
        var host = 0
        while refused.count <= TimingConstants.oauthApprovalMaxAnswered {
            let waiter = try harness.enter()
            for _ in 0..<TimingConstants.oauthApprovalMaxPending {
                host += 1
                refused.append(try harness.open(from: "10.0.\(host / 256).\(host % 256)"))
            }
            _ = desk.owner.refuseAll(as: waiter)
            harness.clock.advance(0.01)
        }
        XCTAssertEqual(desk.browser.outcome(handle: try XCTUnwrap(refused.first)), .gone,
                       "past the cap the oldest refusal is forgotten")
        XCTAssertTrue(isRefused(desk.browser.outcome(handle: try XCTUnwrap(refused.last))))
        guard case .approved = desk.browser.outcome(handle: approved) else {
            return XCTFail("an approval is kept until its page collects it")
        }
    }

    // MARK: - One IPv6 /48 is one party

    private let site = "2001:db8:aa"

    func testSixtySlash64sOfOneSlash48CannotKeepTheOwnerOut() throws {
        _ = try harness.open(from: "\(site):1::1")
        _ = try harness.open(from: "\(site):2::1")
        _ = try fill(from: "192.0.2")
        let mine = try harness.open(from: owner)
        for index in 3...62 {
            XCTAssertEqual(desk.browser.open(try ApprovalDeskHarness.request(),
                                             peer: PeerAddress(host: "\(site):\(index)::1")), .full,
                           "every /64 of the /48 counts as the one party holding its place")
        }
        XCTAssertEqual(desk.owner.pending().filter { $0.address.hasPrefix(site) }.count, 1)
        _ = try harness.enter()
        XCTAssertEqual(desk.browser.submit(handle: mine, typed: try harness.code(of: mine)), .answered)
        guard case .approved = desk.browser.outcome(handle: mine) else { return XCTFail("the owner's request is approved") }
    }

    func testWrongCodesFromManySlash64sOfOneSlash48StopAtTheOnePartyLimit() throws {
        _ = try harness.enter()
        var sent = 0
        for index in 1...60 {
            sent += try guessUntilRefused(from: "\(site):\(index)::1")
        }
        XCTAssertEqual(sent, TimingConstants.oauthApprovalMaxWrongCodesPerAddress)
    }

    func testWrongCodesFromManyPartiesNeverStopTheOwnersNewRequest() throws {
        _ = try harness.enter()
        for index in 1...20 {
            XCTAssertEqual(try guessUntilRefused(from: "198.18.\(index).1"),
                           TimingConstants.oauthApprovalMaxWrongCodesPerAddress)
        }
        let mine = try harness.open(from: owner)
        XCTAssertEqual(desk.browser.submit(handle: mine, typed: try harness.code(of: mine)), .answered)
        guard case .approved = desk.browser.outcome(handle: mine) else { return XCTFail("the owner's request is approved") }
    }

    // MARK: - Stored whether or not the owner waits

    func testARequestOpenedBeforeTheWaitIsListedWhenTheWaitBegins() throws {
        let handle = try harness.open(from: owner)
        XCTAssertNotNil(harness.triesLeft(handle), "its page asks for a code before the owner waits")
        _ = try harness.enter()
        XCTAssertEqual(desk.owner.pending().map(\.address), [owner])
        XCTAssertEqual(desk.browser.submit(handle: handle, typed: try harness.code(of: handle)), .answered)
        guard case .approved = desk.browser.outcome(handle: handle) else { return XCTFail("approved") }
    }

    func testTheRightCodeApprovesNothingWhileNobodyWaits() throws {
        let waiter = try harness.enter()
        let handle = try harness.open(from: owner)
        desk.owner.leave(waiter)
        guard case .wrongCode = desk.browser.submit(handle: handle, typed: try harness.code(of: handle)) else {
            return XCTFail("only a waiting owner's code approves")
        }
    }

    func testAWaitThatEndsLeavesItsRequestsWaiting() throws {
        let waiter = try harness.enter()
        let handle = try harness.open(from: owner)
        desk.owner.leave(waiter)
        XCTAssertNotNil(harness.triesLeft(handle), "what a page sees does not change when the owner stops waiting")
        _ = try harness.enter()
        XCTAssertEqual(desk.owner.pending().map(\.address), [owner])
    }
}
