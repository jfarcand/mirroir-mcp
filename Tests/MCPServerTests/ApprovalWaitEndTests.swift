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
// ABOUTME: Tests for how a wait ends: wrong codes counted across the whole wait, the time limit behind an approval,
// ABOUTME: and how long an approved or a dropped answer waits for its page.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class ApprovalWaitEndTests: XCTestCase {

    private var directory = ""
    private var harness = ApprovalDeskHarness()
    private var timer = ApprovalManualTimer()
    private var server: ApprovalSocketServer?
    private var desk: ApprovalDesk { harness.desk }

    override func setUpWithError() throws {
        directory = try ApprovalSocketDirectory.make()
        harness = ApprovalDeskHarness()
        timer = ApprovalManualTimer()
    }

    override func tearDown() {
        server?.stop()
        server = nil
        try? FileManager.default.removeItem(atPath: directory)
    }

    private func start() throws {
        let started = ApprovalSocketServer(path: ApprovalSocket.path(in: directory), owner: desk.owner,
                                           after: { [timer] in timer.schedule($0, $1) })
        try started.start()
        server = started
    }

    /// A connection that sent `wait` and was told the wait began.
    private func waitingChannel() throws -> any ApprovalChannel {
        let channel = try ApprovalSocketClient(path: ApprovalSocket.path(in: directory)).open()
        try channel.send(.wait)
        XCTAssertEqual(try channel.receive(), .waiting(seconds: TimingConstants.oauthApprovalWaitSeconds))
        return channel
    }

    private var nobodyWaits: Bool {
        (try? desk.browser.open(ApprovalDeskHarness.request(), peer: ApprovalDeskHarness.peer)) == .nobodyWaiting
    }

    private func isRefused(_ outcome: ApprovalDesk.Outcome) -> Bool {
        if case .refused = outcome { return true }
        return false
    }

    private static let notACode = "not a code at all"

    /// Send `count` wrong codes, each request taking as many as it may before
    /// it is refused, each from an address of its own. The handles of the
    /// requests still waiting are returned.
    private func sendWrongCodes(_ count: Int) throws -> [String] {
        var waiting: [String] = []
        var left = count
        var host = 0
        while left > 0 {
            host += 1
            let handle = try harness.open(from: "198.51.100.\(host)")
            let tries = min(TimingConstants.oauthApprovalMaxWrongCodes, left)
            for _ in 0..<tries { _ = desk.browser.submit(handle: handle, typed: Self.notACode) }
            left -= tries
            if tries < TimingConstants.oauthApprovalMaxWrongCodes { waiting.append(handle) }
        }
        return waiting
    }

    // MARK: - Wrong codes across the whole wait

    func testWrongCodesAcrossRequestsEndTheWaitAtTheirLimit() throws {
        let limit = TimingConstants.oauthApprovalMaxWrongCodesPerWait
        let changes = Collected<ApprovalDesk.Change>()
        desk.owner.onChange { changes.add($0) }
        let waiter = try harness.enter()
        let earlier = try sendWrongCodes(limit - 1)
        XCTAssertFalse(nobodyWaits, "one wrong code short of the limit, the wait goes on")
        let last = try harness.open(from: "198.51.100.250")
        XCTAssertEqual(desk.browser.submit(handle: last, typed: Self.notACode), .answered,
                       "the wrong code that reaches the limit ends the wait")
        XCTAssertTrue(nobodyWaits, "no request is stored once the wait ended")
        XCTAssertTrue(isRefused(desk.browser.outcome(handle: last)))
        for handle in earlier {
            XCTAssertTrue(isRefused(desk.browser.outcome(handle: handle)), "every waiting request is refused")
        }
        XCTAssertEqual(changes.values.last, .tooManyWrongCodes(waiter),
                       "the terminal is told why the wait ended, instead of an emptied list")
    }

    func testTheNextWaitStartsWithNoWrongCodes() throws {
        let first = try harness.enter()
        _ = try sendWrongCodes(TimingConstants.oauthApprovalMaxWrongCodesPerWait - 1)
        desk.owner.leave(first)
        _ = try harness.enter()
        _ = try sendWrongCodes(TimingConstants.oauthApprovalMaxWrongCodesPerWait - 1)
        XCTAssertFalse(nobodyWaits, "each wait counts its own wrong codes")
    }

    func testTheTerminalIsToldTheWaitEndedOnWrongCodes() throws {
        try start()
        let channel = try waitingChannel()
        _ = try sendWrongCodes(TimingConstants.oauthApprovalMaxWrongCodesPerWait)
        XCTAssertTrue(waitUntil { self.nobodyWaits }, "the wrong codes ended the wait")
        // The time limit comes after: a connection the wrong codes ended is not told of it.
        timer.fire()
        var replies: [ApprovalReply] = []
        while let reply = try channel.receive() { replies.append(reply) }
        XCTAssertEqual(replies.last, .tooManyWrongCodes, "the last line says why the wait ended")
        XCTAssertEqual(replies.filter { $0 == .tooManyWrongCodes }.count, 1)
        XCTAssertTrue(nobodyWaits)
    }

    // MARK: - The time limit behind an approval

    func testAnApprovalJustBeforeTheTimeLimitIsToldAndTheTimeLimitIsNot() throws {
        try start()
        for round in 1...50 {
            let channel = try waitingChannel()
            let handle = try harness.open()
            XCTAssertEqual(try channel.receive(), .pending(desk.owner.pending()))
            XCTAssertEqual(desk.browser.submit(handle: handle, typed: try harness.code(of: handle)), .answered)
            timer.fire()
            var replies: [ApprovalReply] = []
            while let reply = try channel.receive() { replies.append(reply) }
            XCTAssertEqual(replies, [.approved(clientName: "Example App", address: ApprovalDeskHarness.peer.host)],
                           "round \(round): the approval is told, and the time limit after it is not")
            channel.close()
            XCTAssertTrue(waitUntil { self.nobodyWaits })
        }
    }

    // MARK: - How long an answer waits for its page

    func testAnApprovedAnswerWaitsAMinuteForItsPage() throws {
        let collect = TimeInterval(TimingConstants.oauthApprovalCollectApprovedSeconds)
        _ = try harness.enter()
        let kept = try harness.open(from: "198.51.100.1")
        XCTAssertEqual(desk.browser.submit(handle: kept, typed: try harness.code(of: kept)), .answered)
        _ = try harness.enter()
        let late = try harness.open(from: "198.51.100.2")
        XCTAssertEqual(desk.browser.submit(handle: late, typed: try harness.code(of: late)), .answered)
        harness.clock.advance(collect - 1)
        guard case .approved = desk.browser.outcome(handle: kept) else { return XCTFail("collected in time") }
        harness.clock.advance(1)
        XCTAssertEqual(desk.browser.outcome(handle: late), .gone, "an approval no page collected is gone")
    }

    func testADroppedAnswerWaitsLongerForItsPage() throws {
        let collect = TimeInterval(TimingConstants.oauthApprovalCollectDroppedSeconds)
        XCTAssertGreaterThan(TimingConstants.oauthApprovalCollectDroppedSeconds,
                             TimingConstants.oauthApprovalCollectApprovedSeconds)
        let waiter = try harness.enter()
        let handle = try harness.open()
        _ = desk.owner.refuseAll(as: waiter)
        harness.clock.advance(collect - 1)
        XCTAssertTrue(isRefused(desk.browser.outcome(handle: handle)))
    }

    func testTheCookieLastsAsLongAsEitherAnswerWaits() {
        let longest = max(TimingConstants.oauthApprovalCollectApprovedSeconds,
                          TimingConstants.oauthApprovalCollectDroppedSeconds)
        XCTAssertEqual(ApprovalCookie.lifetime, TimingConstants.oauthApprovalLifetimeSeconds + longest)
    }
}
