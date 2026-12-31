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
// ABOUTME: Tests for the approval socket: a real Unix socket in a short private directory, with the production server and client.
// ABOUTME: A connection is the wait; a probe, a wrong first line or an oversize line approves nothing and ends no one else's wait.

import Darwin
import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class ApprovalSocketTests: XCTestCase {

    private var directory = ""
    private var harness = ApprovalDeskHarness()
    private var timer = ApprovalManualTimer()
    private var server: ApprovalSocketServer?
    private var path: String { ApprovalSocket.path(in: directory) }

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
        let started = ApprovalSocketServer(path: path, owner: harness.desk.owner,
                                           after: { [timer] in timer.schedule($0, $1) })
        try started.start()
        server = started
    }

    /// A connection that sent `wait` and was told the wait began.
    private func waitingChannel() throws -> any ApprovalChannel {
        let channel = try ApprovalSocketClient(path: path).open()
        try channel.send(.wait)
        XCTAssertEqual(try channel.receive(), .waiting(seconds: TimingConstants.oauthApprovalWaitSeconds))
        return channel
    }

    /// Read the reply that says the wait `descriptor` asked for began.
    private func awaitWaiting(_ descriptor: Int32) throws {
        var reader = ApprovalSocket.LineReader(descriptor: descriptor,
                                               maxLineBytes: TimingConstants.oauthApprovalMaxReplyBytes)
        XCTAssertEqual(try reader.next(ApprovalReply.self), .waiting(seconds: TimingConstants.oauthApprovalWaitSeconds))
    }

    /// Whether a wait could begin now, left again at once. Never polled while
    /// a connection may be beginning its own wait: the probe would take its place.
    private var nobodyWaits: Bool {
        guard case .waiting(let probe) = harness.desk.owner.enter() else { return false }
        harness.desk.owner.leave(probe)
        return true
    }

    // MARK: - The owner asks for the iPhone

    func testTheOwnersConnectIsAnsweredWithWhetherThePhoneIsBackAndTakesNoWait() throws {
        for connected in [true, false] {
            let asked = expectation(description: "asked")
            let started = ApprovalSocketServer(path: path, owner: harness.desk.owner)
            try started.start(connectPhone: {
                asked.fulfill()
                return connected
            })
            server = started
            XCTAssertEqual(try ApprovalSocketClient(path: path).connectPhone(), connected)
            wait(for: [asked], timeout: 1)
            XCTAssertTrue(nobodyWaits)
            started.stop()
        }
    }

    func testAServeThatCannotReachThePhoneSaysItIsNotConnected() throws {
        try start()
        XCTAssertFalse(try ApprovalSocketClient(path: path).connectPhone())
    }

    // MARK: - Where the socket lives

    func testTheSocketFitsTheSystemsLimitInThisDirectory() {
        XCTAssertEqual(ApprovalSocket.maxPathBytes, 103)
        XCTAssertLessThanOrEqual(path.utf8.count, ApprovalSocket.maxPathBytes, path)
    }

    func testTheDirectoryMustBePrivate() throws {
        let open = directory + "/open"
        try FileManager.default.createDirectory(atPath: open, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        let refused = ApprovalSocketServer(path: ApprovalSocket.path(in: open), owner: harness.desk.owner)
        XCTAssertThrowsError(try refused.start()) {
            XCTAssertEqual($0 as? ApprovalSocketError, .directoryNotPrivate(open))
            XCTAssertEqual($0.localizedDescription, "\(open) must belong to you and have mode 0700.")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: ApprovalSocket.path(in: open)))
    }

    func testAMissingDirectoryIsMadePrivate() throws {
        let missing = directory + "/new"
        let made = ApprovalSocketServer(path: ApprovalSocket.path(in: missing), owner: harness.desk.owner)
        try made.start()
        defer { made.stop() }
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: missing)[.posixPermissions] as? Int)
        XCTAssertEqual(mode, 0o700)
    }

    func testAPathPastTheLimitIsRefusedByName() {
        let long = directory + "/" + String(repeating: "d", count: 80)
        let longPath = ApprovalSocket.path(in: long)
        let refused = ApprovalSocketServer(path: longPath, owner: harness.desk.owner)
        XCTAssertThrowsError(try refused.start()) {
            XCTAssertEqual($0 as? ApprovalSocketError, .pathTooLong(path: longPath, limit: 103))
            XCTAssertEqual($0.localizedDescription, "The approval socket's path is \(longPath.utf8.count) bytes "
                + "and the system takes at most 103: \(longPath).")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: long), "nothing is made for a path that cannot be bound")
        XCTAssertThrowsError(try ApprovalSocketClient(path: longPath).open()) {
            XCTAssertEqual($0 as? ApprovalSocketError, .pathTooLong(path: longPath, limit: 103))
        }
    }

    func testAStaleSocketIsReplacedAndALiveOneIsNot() throws {
        // A socket file nothing listens on, as a serve that died leaves one.
        var address = try ApprovalSocket.address(of: path)
        let dead = socket(AF_UNIX, SOCK_STREAM, 0)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(dead, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        close(dead)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertFalse(ApprovalSocket.answers(at: path))
        XCTAssertThrowsError(try ApprovalSocketClient(path: path).open()) {
            XCTAssertEqual($0 as? ApprovalSocketError, .noServe(path))
        }

        try start()
        XCTAssertTrue(ApprovalSocket.answers(at: path))
        let second = ApprovalSocketServer(path: path, owner: ApprovalDeskHarness().desk.owner)
        XCTAssertThrowsError(try second.start()) {
            XCTAssertEqual($0 as? ApprovalSocketError, .inUse(path))
        }
        XCTAssertTrue(ApprovalSocket.answers(at: path), "the refused serve left the live socket alone")
        _ = try waitingChannel()
    }

    func testStoppingRemovesTheSocket() throws {
        try start()
        let channel = try waitingChannel()
        server?.stop()
        XCTAssertNil(try channel.receive(), "serve closed the channel")
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertTrue(waitUntil { self.nobodyWaits })
    }

    // MARK: - The wait

    func testARequestStoredBeforeTheWaitIsListedWhenItBegins() throws {
        try start()
        XCTAssertTrue(nobodyWaits)
        _ = try harness.open()
        let channel = try waitingChannel()
        XCTAssertEqual(try channel.receive(), .pending(harness.desk.owner.pending()))
        channel.close()
    }

    func testAConnectionThatClosesEndsTheWait() throws {
        try start()
        let channel = try waitingChannel()
        XCTAssertFalse(nobodyWaits)
        channel.close()
        XCTAssertTrue(waitUntil { self.nobodyWaits })
    }

    func testAKilledWaiterEndsTheWaitAndLeavesTheRequestWaiting() throws {
        try start()
        // The descriptor of a process that was killed is closed by the system, with no last line.
        let descriptor = try ApprovalSocket.connect(to: path)
        try ApprovalSocket.write(ApprovalRequest.wait, to: descriptor)
        try awaitWaiting(descriptor)
        let handle = try harness.open(from: "198.51.100.9")
        close(descriptor)
        XCTAssertTrue(waitUntil { self.nobodyWaits })
        XCTAssertNotNil(harness.triesLeft(handle), "its page cannot tell the owner stopped waiting")
    }

    func testASecondWaiterIsToldItIsBusy() throws {
        try start()
        let first = try waitingChannel()
        let second = try ApprovalSocketClient(path: path).open()
        try second.send(.wait)
        XCTAssertEqual(try second.receive(), .busy)
        XCTAssertNil(try second.receive())
        XCTAssertFalse(nobodyWaits, "the first wait goes on")
        first.close()
    }

    func testTheWaitEndsAtItsTimeLimit() throws {
        try start()
        let channel = try waitingChannel()
        let handle = try harness.open()
        XCTAssertEqual(timer.delays, [TimeInterval(TimingConstants.oauthApprovalWaitSeconds)])
        XCTAssertEqual(try channel.receive(), .pending(harness.desk.owner.pending()))
        timer.fire()
        var replies: [ApprovalReply] = []
        while let reply = try channel.receive() { replies.append(reply) }
        XCTAssertEqual(replies, [.timeLimit], "the time limit is the last line, with no emptied list before it")
        XCTAssertNotNil(harness.triesLeft(handle), "its page cannot tell the wait ran out of time")
        XCTAssertTrue(nobodyWaits)
    }

    // MARK: - Messages

    func testANewRequestIsPushedToTheWaiter() throws {
        try start()
        let channel = try waitingChannel()
        _ = try harness.open(try ApprovalDeskHarness.request(name: "First"), from: "198.51.100.1")
        guard case .pending(let one) = try channel.receive() else { return XCTFail("no list") }
        XCTAssertEqual(one.map(\.clientName), ["First"])
        _ = try harness.open(try ApprovalDeskHarness.request(name: "Second"), from: "198.51.100.2")
        guard case .pending(let two) = try channel.receive() else { return XCTFail("no second list") }
        XCTAssertEqual(two.map(\.clientName), ["First", "Second"])
        XCTAssertEqual(two.map(\.address), ["198.51.100.1", "198.51.100.2"])
    }

    func testAnApprovalFromItsPageIsToldToTheWaiterAndEndsTheWait() throws {
        try start()
        let channel = try waitingChannel()
        let handle = try harness.open()
        let code = try harness.code(of: handle)
        XCTAssertEqual(try channel.receive(), .pending(harness.desk.owner.pending()))
        guard case .wrongCode = harness.desk.browser.submit(handle: handle, typed: "ZZZZ-ZZZZ") else {
            return XCTFail("a wrong code was taken")
        }
        XCTAssertEqual(harness.desk.browser.submit(handle: handle, typed: code.lowercased()), .answered)
        XCTAssertEqual(try channel.receive(), .approved(clientName: "Example App", nameIsVerified: false, returnsTo: "app.example.com", address: ApprovalDeskHarness.peer.host),
                       "the terminal is told which request was approved, with no empty list before it")
        XCTAssertNil(try channel.receive(), "one approval ends the wait and the connection")
        guard case .approved = harness.desk.browser.outcome(handle: handle) else { return XCTFail("not approved") }
        XCTAssertTrue(nobodyWaits)
    }

    func testAnApprovalOfAnotherWaitIsNotToldToThisOne() throws {
        try start()
        let first = try waitingChannel()
        let handle = try harness.open()
        XCTAssertEqual(try first.receive(), .pending(harness.desk.owner.pending()))
        first.close()
        XCTAssertTrue(waitUntil { self.nobodyWaits })
        let second = try waitingChannel()
        XCTAssertEqual(try second.receive(), .pending(harness.desk.owner.pending()),
                       "the request the first wait left is listed again")
        let next = try harness.open(from: "198.51.100.8")
        var list: [ApprovalSummary] = []
        while list.count < 2, case .pending(let pushed) = try second.receive() { list = pushed }
        XCTAssertEqual(list.map(\.address), [ApprovalDeskHarness.peer.host, "198.51.100.8"])
        XCTAssertEqual(harness.desk.browser.submit(handle: next, typed: try harness.code(of: next)), .answered)
        XCTAssertEqual(try second.receive(), .approved(clientName: "Example App", nameIsVerified: false, returnsTo: "app.example.com", address: "198.51.100.8"))
        guard case .refused = harness.desk.browser.outcome(handle: handle) else {
            return XCTFail("the approval refuses the request left waiting")
        }
    }

    func testNoRefusesEveryWaitingRequest() throws {
        try start()
        let channel = try waitingChannel()
        let handle = try harness.open()
        XCTAssertEqual(try channel.receive(), .pending(harness.desk.owner.pending()))
        try channel.send(.refuseAll)
        XCTAssertEqual(try channel.receive(), .refused(count: 1))
        XCTAssertNil(try channel.receive())
        guard case .refused = harness.desk.browser.outcome(handle: handle) else { return XCTFail("not refused") }
    }

    func testRefusingOneCodePushesTheListWithoutItAndNoStillAnswers() throws {
        try start()
        let channel = try waitingChannel()
        harness.bytes.script(["WDJBMJKL", "XRTKLMNP"])
        let refused = try harness.open(from: "198.51.100.1")
        XCTAssertEqual(try channel.receive(), .pending(harness.desk.owner.pending()))
        let kept = try harness.open(from: "198.51.100.2")
        XCTAssertEqual(try channel.receive(), .pending(harness.desk.owner.pending()))
        try channel.send(.refuse(code: try harness.code(of: refused)))
        guard case .pending(let listed) = try channel.receive() else { return XCTFail("no list after the refusal") }
        XCTAssertEqual(listed.map(\.code), [try harness.code(of: kept)])
        guard case .refused = harness.desk.browser.outcome(handle: refused) else { return XCTFail("not refused") }
        try channel.send(.refuseAll)
        XCTAssertEqual(try channel.receive(), .refused(count: 1))
        XCTAssertNil(try channel.receive())
    }

    func testAChoiceCrossesTheSocketAndItsAnswerIsTheList() throws {
        try start()
        let channel = try waitingChannel()
        let handle = try harness.open()
        XCTAssertEqual(try channel.receive(), .pending(harness.desk.owner.pending()))
        let rules = CallerRules(level: .chosen, otherApps: false, apps: [.init("Notes", opens: true)])
        try channel.send(.choose(code: try harness.code(of: handle), rules: rules))
        guard case .pending(let listed) = try channel.receive() else { return XCTFail("no list after the choice") }
        XCTAssertEqual(listed.map(\.rules), [rules])
        try channel.send(.refuseAll)
        XCTAssertEqual(try channel.receive(), .refused(count: 1), "the connection still takes answers")
    }

    func testAnApprovalJustBeforeNoIsToldAndNoIsNotAnswered() throws {
        try start()
        let channel = try waitingChannel()
        let handle = try harness.open()
        XCTAssertEqual(try channel.receive(), .pending(harness.desk.owner.pending()))
        XCTAssertEqual(harness.desk.browser.submit(handle: handle, typed: try harness.code(of: handle)), .answered)
        // The approval may have ended the connection before `no` reaches it:
        // the send then fails, as the prompt allows, and the replies still read.
        try? channel.send(.refuseAll)
        var replies: [ApprovalReply] = []
        while let reply = try channel.receive() { replies.append(reply) }
        XCTAssertEqual(replies, [.approved(clientName: "Example App", nameIsVerified: false, returnsTo: "app.example.com", address: ApprovalDeskHarness.peer.host)],
                       "the terminal is told of the approval, and of nothing after it")
    }

    func testTheListSentToThePromptHoldsEachCodeAndNoHandle() throws {
        try start()
        let descriptor = try ApprovalSocket.connect(to: path)
        defer { close(descriptor) }
        try ApprovalSocket.write(ApprovalRequest.wait, to: descriptor)
        try awaitWaiting(descriptor)
        // The probe that saw the wait stored a request of its own: the codes are scripted after it.
        harness.bytes.script(["WDJBMJKL", "XRTKLMNP"])
        let first = try harness.open(from: "198.51.100.1")
        let second = try harness.open(from: "198.51.100.2")
        guard harness.desk.browser.submit(handle: first, typed: "WDJB-MJKL") == .answered else {
            return XCTFail("the code the Mac shows did not approve its request")
        }
        // A read that waits longer than this means the approval never ended the wait.
        var limit = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var received = Data()
        var chunk = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = read(descriptor, &chunk, chunk.count)
            guard count > 0 else { break }
            received.append(contentsOf: chunk[..<count])
        }
        let text = String(decoding: received, as: UTF8.self)
        XCTAssertTrue(text.contains("approved"), text)
        XCTAssertFalse(text.contains(#""_0":[]"#), "an empty list was pushed before the approval: \(text)")
        XCTAssertTrue(text.contains("WDJB-MJKL") && text.contains("XRTK-LMNP"), "the owner is shown each code: \(text)")
        for secret in [first, second, ApprovalDeskHarness.browser] {
            XCTAssertFalse(text.contains(secret), "serve sent a handle or a cookie to the prompt")
        }
    }

    // MARK: - What approves nothing

    func testAFirstLineThatIsNotWaitGetsNoAnswer() throws {
        try start()
        let owner = try waitingChannel()
        let handle = try harness.open()
        let code = try harness.code(of: handle)
        XCTAssertEqual(try owner.receive(), .pending(harness.desk.owner.pending()))
        let stranger = try ApprovalSocketClient(path: path).open()
        try stranger.send(.refuseAll)
        XCTAssertNil(try stranger.receive(), "no as a first line is answered by a closed connection")
        let raw = try ApprovalSocket.connect(to: path)
        defer { close(raw) }
        try ApprovalSocket.write(["confirm": ["typed": code]], to: raw)
        XCTAssertTrue(waitUntil { self.harness.triesLeft(handle) == TimingConstants.oauthApprovalMaxWrongCodes },
                      "the request still waits")
        XCTAssertEqual(harness.desk.owner.pending().count, 1)
        try owner.send(.refuseAll)
        XCTAssertEqual(try owner.receive(), .refused(count: 1), "the owner's wait was untouched")
    }

    func testAProbeDuringAWaitChangesNothing() throws {
        try start()
        let owner = try waitingChannel()
        let handle = try harness.open()
        let code = try harness.code(of: handle)
        XCTAssertEqual(try owner.receive(), .pending(harness.desk.owner.pending()))
        for _ in 0..<20 { XCTAssertTrue(ApprovalSocket.answers(at: path)) }
        XCTAssertEqual(harness.triesLeft(handle), TimingConstants.oauthApprovalMaxWrongCodes)
        XCTAssertEqual(harness.desk.browser.submit(handle: handle, typed: code), .answered)
        XCTAssertEqual(try owner.receive(), .approved(clientName: "Example App", nameIsVerified: false, returnsTo: "app.example.com", address: ApprovalDeskHarness.peer.host))
    }

    func testALineAfterTheWaitOtherThanNoEndsTheWait() throws {
        try start()
        let owner = try waitingChannel()
        let handle = try harness.open()
        XCTAssertEqual(try owner.receive(), .pending(harness.desk.owner.pending()))
        try owner.send(.wait)
        XCTAssertNil(try owner.receive())
        XCTAssertTrue(waitUntil { self.nobodyWaits })
        guard case .wrongCode = harness.desk.browser.submit(handle: handle, typed: try harness.code(of: handle)) else {
            return XCTFail("a code typed after its wait ended approved its request")
        }
    }

    func testAnOversizeLineClosesTheConnection() throws {
        try start()
        let descriptor = try ApprovalSocket.connect(to: path)
        defer { close(descriptor) }
        try ApprovalSocket.write(ApprovalRequest.wait, to: descriptor)
        try awaitWaiting(descriptor)
        let handle = try harness.open()
        let flood = [UInt8](repeating: UInt8(ascii: "A"), count: TimingConstants.oauthApprovalMaxLineBytes * 2)
        _ = flood.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        XCTAssertTrue(waitUntil { self.nobodyWaits })
        XCTAssertNotNil(harness.triesLeft(handle), "its page cannot tell the wait ended")
    }

    func testALineThatIsNotAMessageClosesTheConnection() throws {
        try start()
        let descriptor = try ApprovalSocket.connect(to: path)
        defer { close(descriptor) }
        try ApprovalSocket.write(ApprovalRequest.wait, to: descriptor)
        try awaitWaiting(descriptor)
        try ApprovalSocket.write(["approve": "everything"], to: descriptor)
        XCTAssertTrue(waitUntil { self.nobodyWaits })
    }
}
