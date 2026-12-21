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
// ABOUTME: Tests for how a wait ends: the time limit behind an approval,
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

    /// Whether a wait could begin now, left again at once.
    private var nobodyWaits: Bool {
        guard case .waiting(let probe) = desk.owner.enter() else { return false }
        desk.owner.leave(probe)
        return true
    }

    private func isRefused(_ outcome: ApprovalDesk.Outcome) -> Bool {
        if case .refused = outcome { return true }
        return false
    }

    // MARK: - The time limit behind an approval

    func testAnApprovalJustBeforeTheTimeLimitIsToldAndTheTimeLimitIsNot() throws {
        try start()
        for round in 1...50 {
            let channel = try waitingChannel()
            // The server sends .waiting before it lists existing requests. Its timer
            // is armed after that list, so this request can only arrive as a push.
            XCTAssertTrue(waitUntil { self.timer.scheduled == 1 }, "round \(round): wait timer was not armed")
            let handle = try harness.open()
            XCTAssertEqual(try channel.receive(), .pending(desk.owner.pending()))
            XCTAssertEqual(desk.browser.submit(handle: handle, typed: try harness.code(of: handle)), .answered)
            timer.fire()
            var replies: [ApprovalReply] = []
            while let reply = try channel.receive() { replies.append(reply) }
            XCTAssertEqual(replies, [.approved(clientName: "Example App", nameIsVerified: false, returnsTo: "app.example.com", address: ApprovalDeskHarness.peer.host)],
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
