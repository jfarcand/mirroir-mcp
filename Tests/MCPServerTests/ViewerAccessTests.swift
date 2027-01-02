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
// ABOUTME: Tests who gets into the loopback viewer: one-time links, the owner's answer, silence, quiet and closed pages.
// ABOUTME: A scripted owner stands in for the dialog, which needs a click at the Mac; the clock is the test's own.

import CoreFoundation
import XCTest
import HelperLib
@testable import mirroir_mcp

final class ViewerAccessTests: XCTestCase {

    /// Holds each question until the test answers it, or its page is gone.
    private final class HeldOwner: ViewerApprovalAsking, @unchecked Sendable {
        // @unchecked Sendable: `questions` is under `lock`.
        private let lock = NSLock()
        private var questions: [ViewerApprovalQuestion] = []
        private let answers = DispatchSemaphore(value: 0)
        private var next = ViewerApprovalAnswer.unanswered

        var asked: [ViewerApprovalQuestion] { lock.withLock { questions } }

        func answer(_ answer: ViewerApprovalAnswer) {
            lock.withLock { next = answer }
            answers.signal()
        }

        func ask(_ question: ViewerApprovalQuestion, call: MCPCallControl) -> ViewerApprovalAnswer {
            lock.withLock { questions.append(question) }
            call.onCancel { [answers] in answers.signal() }
            answers.wait()
            return lock.withLock { next }
        }
    }

    private final class Clock: @unchecked Sendable {
        // @unchecked Sendable: `current` is under `lock`.
        private let lock = NSLock()
        private var current = Date(timeIntervalSince1970: 1_000_000)
        var now: Date { lock.withLock { current } }
        func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
    }

    private let serveToken = ViewerFixtures.serveToken
    private let clock = Clock()
    private let owner = HeldOwner()
    private var lockFile = ""

    override func setUp() { lockFile = NSTemporaryDirectory() + UUID().uuidString + "/asking.lock" }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: (lockFile as NSString).deletingLastPathComponent)
    }

    private func access() -> ViewerAccess {
        ViewerAccess(serveToken: serveToken, asking: owner, lockPath: { [lockFile] in lockFile },
                     now: { [clock] in clock.now }, pause: { _ in })
    }

    private func waitUntil(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if condition() { return true }
            usleep(5_000)
        }
        return false
    }

    /// Ask, have the owner answer, and return the token and how its page is told.
    private func ask(_ access: ViewerAccess, answered answer: ViewerApprovalAnswer,
                     file: StaticString = #filePath, line: UInt = #line) throws -> (token: String, state: ViewerAccess.State?) {
        let before = owner.asked.count
        guard case .asking(let token, let number) = access.ask() else {
            XCTFail("nobody was asked", file: file, line: line)
            return ("", nil)
        }
        XCTAssertTrue(waitUntil { owner.asked.count == before + 1 }, file: file, line: line)
        XCTAssertEqual(owner.asked.last?.number, number, "both sides show one number", file: file, line: line)
        XCTAssertEqual(access.state(of: token), .waiting, file: file, line: line)
        XCTAssertFalse(access.admits(token), "a page that waits is not let in", file: file, line: line)
        owner.answer(answer)
        var state: ViewerAccess.State?
        XCTAssertTrue(waitUntil {
            state = access.state(of: token)
            return state != .waiting
        }, file: file, line: line)
        // The lock file is released just after the answer is kept.
        XCTAssertTrue(waitUntil { !OpenQuestion.isOpen(at: lockFile) }, file: file, line: line)
        return (token, state)
    }

    // MARK: - Links

    func testALinkLetsOneBrowserInOnce() throws {
        let access = access()
        let code = ViewerLink.code(serveToken: serveToken, now: clock.now)
        let token = try XCTUnwrap(access.redeem(code))
        XCTAssertTrue(access.admits(token))
        XCTAssertEqual(access.state(of: token), .allowed)
        XCTAssertNil(access.redeem(code), "used")
        XCTAssertTrue(owner.asked.isEmpty, "a link asks nobody")
    }

    func testALinkExpiresAndCannotBeStretchedOrForged() {
        let access = access()
        let code = ViewerLink.code(serveToken: serveToken, now: clock.now)
        XCTAssertNil(access.redeem(ViewerLink.code(serveToken: String(repeating: "00", count: 32), now: clock.now)))
        var parts = code.split(separator: ".").map(String.init)
        parts[0] = String((Int(parts[0]) ?? 0) + 1)
        XCTAssertNil(access.redeem(parts.joined(separator: ".")), "the expiry is signed")
        XCTAssertNil(access.redeem(ViewerLink.code(serveToken: serveToken, now: clock.now.addingTimeInterval(30))),
                     "a code may not claim more than its minute")
        for wrong in ["", ".", "..", "1.2", code + ".x", serveToken] { XCTAssertNil(access.redeem(wrong), wrong) }
        clock.advance(ViewerLink.validSeconds)
        XCTAssertNil(access.redeem(code), "expired")
    }

    func testTheLinkNeverCarriesTheServeTokenAndSitsInTheFragment() throws {
        let link = ViewerLink.url(page: "http://127.0.0.1:8766/", serveToken: serveToken)
        XCTAssertFalse(link.contains(serveToken))
        let parts = try XCTUnwrap(URLComponents(string: link))
        XCTAssertNil(parts.query)
        XCTAssertEqual(parts.path, "/")
        XCTAssertTrue(try XCTUnwrap(parts.fragment).hasPrefix("link="))
    }

    // MARK: - The owner's answer

    func testOnlyAllowLetsABrowserIn() throws {
        let access = access()
        let allowed = try ask(access, answered: .allowed)
        XCTAssertEqual(allowed.state, .allowed)
        XCTAssertTrue(access.admits(allowed.token))
        for (answer, state) in [(ViewerApprovalAnswer.unanswered, ViewerAccess.State.unanswered),
                                (.notShown("no screen"), .unanswered), (.refused, .refused)] {
            let result = try ask(access, answered: answer)
            XCTAssertEqual(result.state, state)
            XCTAssertFalse(access.admits(result.token))
            XCTAssertNil(access.state(of: result.token), "an answer other than yes is told once")
        }
    }

    func testARefusalKeepsTheMacQuietButALinkStillWorks() throws {
        let access = access()
        _ = try ask(access, answered: .refused)
        guard case .notAsked = access.ask() else { return XCTFail("asked again right after a no") }
        XCTAssertNotNil(access.redeem(ViewerLink.code(serveToken: serveToken, now: clock.now)))
        clock.advance(AppApprovals.refusalSeconds)
        XCTAssertEqual(try ask(access, answered: .allowed).state, .allowed)
    }

    func testTwoUnansweredQuestionsKeepTheMacQuiet() throws {
        let access = access()
        for _ in 0..<AppApprovals.unansweredLimit { _ = try ask(access, answered: .unanswered) }
        guard case .notAsked = access.ask() else { return XCTFail("asked an empty chair again") }
        clock.advance(AppApprovals.refusalSeconds)
        XCTAssertEqual(try ask(access, answered: .allowed).state, .allowed)
    }

    func testOneQuestionAtATimeOnTheWholeMac() throws {
        let access = access()
        guard case .asking = access.ask() else { return XCTFail("nobody was asked") }
        guard case .notAsked = access.ask() else { return XCTFail("two questions at once") }
        XCTAssertTrue(OpenQuestion.isOpen(at: lockFile), "input to the phone is held while it shows")
        XCTAssertTrue(waitUntil { owner.asked.count == 1 })
        owner.answer(.unanswered)
        XCTAssertTrue(waitUntil { !OpenQuestion.isOpen(at: lockFile) })

        let another = try XCTUnwrap(OpenQuestion.open(at: lockFile))
        guard case .notAsked = access.ask() else { return XCTFail("asked over another process's question") }
        withExtendedLifetime(another) {}
    }

    func testAPageThatClosedTakesItsQuestionAwayAndIsNeverLetIn() {
        let access = access()
        guard case .asking(let token, _) = access.ask() else { return XCTFail("nobody was asked") }
        XCTAssertTrue(waitUntil { owner.asked.count == 1 })
        clock.advance(ViewerAccess.abandonedSeconds + 1)
        XCTAssertTrue(waitUntil { !OpenQuestion.isOpen(at: lockFile) }, "the question was withdrawn")
        XCTAssertTrue(waitUntil { access.state(of: token) == nil })
        XCTAssertFalse(access.admits(token))
        guard case .asking = access.ask() else { return XCTFail("a closed page is no refusal") }
        XCTAssertTrue(waitUntil { owner.asked.count == 2 })
        owner.answer(.unanswered)
        XCTAssertTrue(waitUntil { !OpenQuestion.isOpen(at: lockFile) })
    }

    // MARK: - Afterwards

    func testSigningOutAndAnotherServeEndAToken() throws {
        let first = access()
        let token = try XCTUnwrap(first.redeem(ViewerLink.code(serveToken: serveToken, now: clock.now)))
        XCTAssertFalse(access().admits(token), "a restarted serve knows nobody")
        first.end(token)
        XCTAssertFalse(first.admits(token))
        XCTAssertFalse(first.admits(nil))
    }

    func testTheOldestBrowserMakesRoom() throws {
        let access = access()
        let tokens = try (0...ViewerAccess.maxAllowed).map { _ in
            try XCTUnwrap(access.redeem(ViewerLink.code(serveToken: serveToken, now: clock.now)))
        }
        XCTAssertFalse(access.admits(tokens[0]))
        XCTAssertTrue(tokens.dropFirst().allSatisfy(access.admits))
    }

    func testTheDialogAllowsOnItsAllowButtonAlone() {
        XCTAssertEqual(MacApprovalDialog.viewerAnswer(CFOptionFlags(kCFUserNotificationDefaultResponse)), .allowed)
        XCTAssertEqual(MacApprovalDialog.viewerAnswer(CFOptionFlags(kCFUserNotificationAlternateResponse)), .refused)
        for other in [kCFUserNotificationOtherResponse, kCFUserNotificationCancelResponse] {
            XCTAssertEqual(MacApprovalDialog.viewerAnswer(CFOptionFlags(other)), .unanswered)
        }
        XCTAssertTrue(MacApprovalDialog.message(ViewerApprovalQuestion(number: "0427", seconds: 60)).contains("0427"))
    }
}
