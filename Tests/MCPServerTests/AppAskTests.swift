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
// ABOUTME: The ask socket end to end: the server's client, a real Unix socket, and the menu bar app's window behind it.
// ABOUTME: Every way a question can end without a click on Allow opens nothing, and the owner is never asked twice.

import AppKit
import os
import SwiftUI
import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class AppAskTests: XCTestCase {

    /// Stands in for macOS's dialog, which needs a person, and counts its questions.
    private final class Dialog: AppApprovalAsking {
        let asked = OSAllocatedUnfairLock(initialState: 0)
        func ask(_ question: AppApprovalQuestion, call: MCPCallControl) -> AppApprovalAnswer {
            asked.withLock { $0 += 1 }
            return .once
        }
    }

    private var directory = ""
    private let dialog = Dialog()
    private var listeners: [AppAskListener] = []
    private var path: String { directory + "/app.sock" }
    private let mail = AppApprovalQuestion(app: "Mail", client: "claude-code", seconds: 30)

    override func setUpWithError() throws { directory = try ApprovalSocketDirectory.make() }

    override func tearDown() {
        listeners.forEach { $0.stop() }
        listeners = []
        try? FileManager.default.removeItem(atPath: directory)
    }

    private func listen(ended: @escaping @Sendable (AppAskRequest) -> Void = { _ in },
                        asked: @escaping @Sendable (AppAskRequest) -> Void) throws {
        let listener = AppAskListener(path: path, asked: asked, ended: ended)
        try listener.start()
        listeners.append(listener)
    }

    private var client: AppAskClient { AppAskClient(path: { [path] in path }, dialog: dialog) }

    private func ask(_ question: AppApprovalQuestion? = nil, call: MCPCallControl = MCPCallControl()) -> AppApprovalAnswer {
        client.ask(question ?? mail, call: call)
    }

    private var dialogs: Int { dialog.asked.withLock { $0 } }

    func testEachAnswerOfTheAppIsTheServersAndNoDialogShows() throws {
        let answers: [(AppAsk.Answer, AppApprovalAnswer)] = [(.once, .once), (.session, .session), (.refused, .refused)]
        let next = OSAllocatedUnfairLock(initialState: answers.map(\.0))
        let questions = OSAllocatedUnfairLock<[AppAsk.Question]>(initialState: [])
        try listen { request in
            questions.withLock { $0.append(request.question) }
            request.answer(next.withLock { $0.removeFirst() })
        }
        for (_, expected) in answers { XCTAssertEqual(ask(), expected) }
        XCTAssertEqual(questions.withLock { $0 }, Array(repeating: .init(app: "Mail", client: "claude-code", seconds: 30), count: 3))
        XCTAssertEqual(dialogs, 0)
    }

    func testTheDialogAsksWhenNoAppListensOrItLeftItsSocketBehind() throws {
        XCTAssertEqual(ask(), .once)
        XCTAssertEqual(dialogs, 1)
        FileManager.default.createFile(atPath: path, contents: nil)
        XCTAssertEqual(ask(), .once)
        XCTAssertEqual(dialogs, 2)
        try listen { $0.answer(.refused) }
        XCTAssertEqual(ask(), .refused, "a socket left behind is replaced")
        XCTAssertEqual(dialogs, 2)
    }

    func testAnAppThatQuitsWithoutAnsweringRefuses() throws {
        let asked = expectation(description: "asked")
        try listen { _ in asked.fulfill() }
        let answered = expectation(description: "answered")
        DispatchQueue.global().async { [client, mail] in
            XCTAssertEqual(client.ask(mail, call: MCPCallControl()), .refused)
            answered.fulfill()
        }
        wait(for: [asked], timeout: 10)
        listeners.first?.stop()
        wait(for: [answered], timeout: 10)
        XCTAssertEqual(dialogs, 0)
    }

    func testACancelledCallAndOneNobodyAnswersEndTheQuestionInTheApp() throws {
        let call = MCPCallControl()
        let ended = expectation(description: "ended")
        ended.expectedFulfillmentCount = 2
        try listen(ended: { _ in ended.fulfill() }, asked: { request in
            if request.question.seconds == 30 { call.cancel(reason: nil) }
        })
        XCTAssertEqual(ask(call: call), .unanswered)
        XCTAssertEqual(ask(AppApprovalQuestion(app: "Mail", client: nil, seconds: 1)), .unanswered)
        wait(for: [ended], timeout: 10)
        XCTAssertEqual(dialogs, 0)
    }

    func testAFieldTheOtherSideDoesNotKnowIsIgnoredAndNamesAreMadeSafe() throws {
        let question = OSAllocatedUnfairLock<AppAsk.Question?>(initialState: nil)
        try listen { request in
            question.withLock { $0 = request.question }
            request.answer(.once)
        }
        struct Later: Codable { let app: String; let client: String; let seconds: Int; let icon: String }
        let connection = LocalSocketConnection(descriptor: try ApprovalSocket.connect(to: path))
        try connection.write(Later(app: "Mail\nApp Store", client: "\u{202E}edoc", seconds: 600, icon: "x"))
        var reader = ApprovalSocket.LineReader(descriptor: connection.descriptor, maxLineBytes: AppAsk.maxLineBytes)
        XCTAssertEqual(try reader.next(AppAsk.Reply.self), .init(answer: .once))
        XCTAssertEqual(question.withLock { $0 }, .init(app: "Mail App Store", client: "edoc", seconds: AppApprovals.answerSeconds))
    }

    func testASecondAppDoesNotTakeTheSocketAndTheDirectoryMustBePrivate() throws {
        try listen { $0.answer(.once) }
        let second = AppAskListener(path: path, asked: { _ in }, ended: { _ in })
        XCTAssertThrowsError(try second.start()) { XCTAssertEqual($0 as? ApprovalSocketError, .inUse(path)) }
        XCTAssertEqual(ask(), .once)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory)
        let open = AppAskListener(path: directory + "/other.sock", asked: { _ in }, ended: { _ in })
        XCTAssertThrowsError(try open.start()) { XCTAssertEqual($0 as? ApprovalSocketError, .directoryNotPrivate(directory)) }
    }

    // MARK: - The window

    /// Ask off the main thread, which the window needs.
    private func asking(call: MCPCallControl = MCPCallControl()) -> Task<AppApprovalAnswer, Never> {
        Task.detached { [client, mail] in client.ask(mail, call: call) }
    }

    @MainActor
    private func waitFor(_ what: String, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(10)
        while !done() {
            guard Date() < end else { return XCTFail("\(what) did not come") }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    @MainActor
    func testTheWindowShowsOneQuestionAndClosingItRefuses() async throws {
        let window = MenuBarAsk(path: path, present: { _ in })
        window.start()
        defer { window.stop() }
        let first = asking()
        await waitFor("the window") { window.panel != nil }
        let second = await asking().value
        XCTAssertEqual(second, .refused, "one question at a time")
        window.panel?.close()
        let answer = await first.value
        XCTAssertEqual(answer, .refused)
        XCTAssertNil(window.panel)
    }

    @MainActor
    func testTheWindowGoesWhenTheCallIsCancelled() async throws {
        let window = MenuBarAsk(path: path, present: { _ in })
        window.start()
        defer { window.stop() }
        let call = MCPCallControl()
        let asked = asking(call: call)
        await waitFor("the window") { window.panel != nil }
        call.cancel(reason: nil)
        await waitFor("its end") { window.panel == nil }
        let answer = await asked.value
        XCTAssertEqual(answer, .unanswered)
    }

    @MainActor
    func testTheAppTakesTheSocketOnceTheOneBeforeItIsGone() async throws {
        try listen { $0.answer(.refused) }
        let window = MenuBarAsk(path: path, present: { _ in })
        window.start()
        defer { window.stop() }
        listeners.first?.stop()
        let path = path
        await waitFor("the socket") { ApprovalSocket.answers(at: path) }
    }

    /// A name macOS does not know would leave the quieter system alert in its place.
    func testTheApprovalSoundShipsWithMacOS() {
        XCTAssertNotNil(NSSound(named: ApprovalSound.name))
    }

    /// The real window with the real view: a key a program posts is dropped, Return, Enter and Space answer
    /// nothing, and Escape refuses.
    @MainActor
    func testNoKeyAllowsAndEscapeRefuses() throws {
        var answers: [AppAsk.Answer] = []
        var foreign = 0
        let panel = MenuBarAskPanel()
        defer { panel.close() }
        panel.onForeignInput = { foreign += 1 }
        panel.contentView = NSHostingView(rootView: MenuBarAskView(
            question: .init(app: "Mail", client: nil, seconds: 60), until: Date().addingTimeInterval(60),
            refusedOthers: false) { answers.append($0) })
        panel.contentView?.layoutSubtreeIfNeeded()
        // On screen, or its keys go nowhere; never seen, and never given the keyboard of who runs the tests.
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        func key(_ characters: String, _ code: UInt16) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        }
        let escape = try key("\u{1B}", 53)
        panel.sendEvent(escape)
        XCTAssertEqual(foreign, 1, "this process made the event, not the keyboard")
        // Past the filter, as a key of the keyboard goes.
        for (characters, code) in [("\r", UInt16(36)), ("\u{3}", 76), (" ", 49)] {
            panel.keyDown(with: try key(characters, code))
        }
        XCTAssertEqual(answers, [])
        panel.keyDown(with: escape)
        XCTAssertEqual(answers, [.refused])
    }

    @MainActor
    func testOnlyHardwareAnswersAndNotAClickMeantForWhatWasThere() {
        let shown: TimeInterval = 100
        let settled = shown + MenuBarAskPanel.settleSeconds
        XCTAssertEqual(MenuBarAskPanel.verdict(source: 0, time: settled, shownAt: shown), .pass)
        XCTAssertEqual(MenuBarAskPanel.verdict(source: 0, time: shown + 0.1, shownAt: shown), .tooSoon)
        XCTAssertEqual(MenuBarAskPanel.verdict(source: 412, time: settled, shownAt: shown), .foreign)
    }
}
