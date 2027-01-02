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
// ABOUTME: Tests for mirroir.app's sharing session over the real socket: codes die with their window, and ends reach one share.
// ABOUTME: Also that a request is told of once, without its code, and that sharing works with no agent answering.

import Foundation
import HelperLib
import XCTest
@testable import mirroir_mcp

@MainActor
final class MenuBarSharingTests: XCTestCase {

    private let directory = SharingDirectory()
    private let connections = StandInConnections()
    private var engine: SharingEngine!
    private var signIn: OwnerSignIn!
    private var server: ShareSocketServer!
    private var sharing: MenuBarSharing!
    private var told: [MenuBarSharingModel.Title] = []

    override func setUp() async throws {
        let engine = SharingEngine(directory: directory.path, isServe: true)
        engine.watch(connections)
        signIn = OwnerSignIn(store: OwnerBrowserStore(directory: directory.path), changed: { engine.changed() })
        self.engine = engine
        server = ShareSocketServer(directory: directory.path, service: ShareOwnerService(
            engine: engine, signIn: signIn, origin: "https://mac.example.com"))
        try server.start()
        sharing = MenuBarSharing(directory: directory.path, retryDelay: 0.05)
        sharing.onNewRequest = { [weak self] in self?.told.append($0) }
        sharing.start()
        await wait("the list") { self.sharing.facts.view?.page != nil }
    }

    override func tearDown() async throws {
        sharing.stop()
        server.stop()
        try directory.remove()
    }

    private func wait(_ what: String, line: UInt = #line, until done: () -> Bool) async {
        let end = Date(timeIntervalSinceNow: 5)
        while !done() {
            guard Date() < end else { return XCTFail("timed out waiting for \(what)", line: line) }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    private func share(_ name: String) async throws -> (id: ShareID, token: String) {
        let made = try engine.share(with: name, lasting: 3_600)
        await wait(name) { self.sharing.share(made.share.id) != nil }
        return (made.share.id, made.token)
    }

    private func ask(_ share: (id: ShareID, token: String), from browser: String = "priya") async {
        _ = engine.ask(link: share.token, browser: browser, label: "Firefox on Windows", address: "198.51.100.61")
        await wait("the request") { self.sharing.share(share.id)?.waiting != nil }
    }

    private func submit(_ code: String, from browser: String = "priya") -> Bool {
        if case .letIn = engine.submit(browser: browser, typed: code, label: "Firefox on Windows", address: "") { return true }
        return false
    }

    /// Open the window of `share` and read its code.
    private func code(of share: ShareID) async -> ShownGuestCode? {
        sharing.openLetIn(share)
        await wait("the code") { if case .waiting = self.sharing.letIn?.state { return true } else { return false } }
        guard case .waiting(let code) = sharing.letIn?.state else { return nil }
        return code
    }

    // MARK: - Letting in

    func testTheCodeLetsInAndTheWindowSaysSo() async throws {
        let priya = try await share("Priya")
        await ask(priya)
        let shown = await code(of: priya.id)
        let code = try XCTUnwrap(shown)
        XCTAssertTrue(sharing.facts.isLettingIn, "an app's code must be hidden")
        XCTAssertTrue(submit(code.code))
        await wait("the admission") { self.sharing.letIn?.state == .letIn }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(sharing.letIn?.state, .letIn, "it stays what it is")
        sharing.closeCodes()
        XCTAssertFalse(sharing.facts.isLettingIn)
    }

    func testClosingTheWindowStopsTheCode() async throws {
        let priya = try await share("Priya")
        await ask(priya)
        let shown = await code(of: priya.id)
        let code = try XCTUnwrap(shown)
        sharing.closeCodes()
        // The agent sees the connection close a moment later.
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(submit(code.code))
        XCTAssertNil(sharing.letIn)
    }

    func testOpeningAnotherWindowStopsTheFirstCode() async throws {
        let (priya, leo) = (try await share("Priya"), try await share("Leo"))
        await ask(priya)
        await ask(leo, from: "leo")
        let shown = await code(of: priya.id)
        let first = try XCTUnwrap(shown)
        let second = await code(of: leo.id)
        XCTAssertEqual(sharing.letIn?.name, "Leo")
        XCTAssertNotNil(second)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(submit(first.code))
    }

    func testQuittingStopsTheCode() async throws {
        let priya = try await share("Priya")
        await ask(priya)
        let shown = await code(of: priya.id)
        let code = try XCTUnwrap(shown)
        sharing.stop()
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(submit(code.code))
    }

    func testRefusingRefusesTheRequestOnScreenAndKeepsTheShare() async throws {
        let priya = try await share("Priya")
        await ask(priya)
        let shown = await code(of: priya.id)
        let code = try XCTUnwrap(shown)
        sharing.refuse(code.waiting.id)
        await wait("the refusal") { self.sharing.letIn?.state == .refused }
        XCTAssertNotNil(sharing.share(priya.id))
        XCTAssertFalse(submit(code.code))
        // A link made since must not change what the window says.
        _ = try engine.newLink(for: priya.id)
        await wait("the new link") { self.sharing.share(priya.id)?.trouble == nil }
        XCTAssertEqual(sharing.letIn?.state, .refused)
    }

    func testAShareThatIsGoneOpensNoOtherGuestsCode() async throws {
        let (priya, robin) = (try await share("Priya"), try await share("Robin"))
        await ask(priya)
        _ = await code(of: priya.id)
        _ = engine.end(robin.id, from: .page)
        await wait("the end") { self.sharing.share(robin.id) == nil }
        sharing.openLetIn(robin.id)
        XCTAssertNil(sharing.letIn)
    }

    func testWhatWentWrongElsewhereIsNotShownBesideACode() async throws {
        let (priya, robin) = (try await share("Priya"), try await share("Robin"))
        await ask(priya)
        _ = await code(of: priya.id)
        // The request on screen ended just before the press.
        sharing.refuse(UUID())
        await wait("the failure") { self.sharing.codeFailure != nil }
        XCTAssertNil(sharing.facts.failure, "the menu has nothing to do with it")
        sharing.openLetIn(robin.id)
        XCTAssertNil(sharing.codeFailure)
    }

    func testAShareEndedElsewhereTakesItsCodeAway() async throws {
        let priya = try await share("Priya")
        await ask(priya)
        let shown = await code(of: priya.id)
        XCTAssertNotNil(shown)
        _ = engine.end(priya.id, from: .page)
        await wait("the end") { self.sharing.letIn?.state == .shareOver }
    }

    func testWithoutTheAgentNoCodeShowsAndNobodyIsShownAsWatching() async throws {
        let priya = try await share("Priya")
        await ask(priya)
        _ = await code(of: priya.id)
        server.stop()
        await wait("no code") { self.sharing.letIn?.state == .noAnswer }
        await wait("the files") { self.sharing.facts.view.map { $0.page == nil } ?? false }
        XCTAssertFalse(sharing.facts.shares.contains(where: \.isWatching))
    }

    // MARK: - Ending

    func testAnEndReachesTheShareNamedAndNoOther() async throws {
        let (robin, priya) = (try await share("Robin"), try await share("Priya"))
        sharing.end(robin.id)
        await wait("the end") { self.sharing.share(robin.id) == nil }
        XCTAssertNotNil(sharing.share(priya.id))
        sharing.end(robin.id)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNotNil(sharing.share(priya.id), "a second click ends nobody else")
    }

    func testAnEndWorksWithoutTheAgent() async throws {
        let (robin, priya) = (try await share("Robin"), try await share("Priya"))
        server.stop()
        await wait("the files") { self.sharing.facts.view.map { $0.page == nil } ?? false }
        sharing.end(robin.id)
        await wait("the end") { self.sharing.share(robin.id) == nil }
        XCTAssertNotNil(sharing.share(priya.id))
        sharing.end(nil)
        await wait("everyone") { self.sharing.facts.shares.isEmpty }
        XCTAssertNil(sharing.facts.failure)
    }

    // MARK: - Sharing

    func testALinkIsShownOnItsPageAndNowhereElse() async throws {
        sharing.show(.form)
        sharing.makeLink(for: " Leo ", lasting: 3_600)
        await wait("the link") { if case .link = self.sharing.page { return true } else { return false } }
        guard case .link(let link) = sharing.page else { return XCTFail("no link") }
        XCTAssertEqual(link.name, "Leo")
        XCTAssertFalse(String(describing: sharing.facts).contains(link.url))
        sharing.show(nil)
        XCTAssertNil(sharing.page)
    }

    func testWhyALinkWasNotMadeIsSaidOnItsPage() async throws {
        _ = try await share("Leo")
        sharing.show(.form)
        sharing.makeLink(for: "leo", lasting: 3_600)
        await wait("the refusal") { self.sharing.pageFailure != nil }
        XCTAssertEqual(sharing.page, .form)
        XCTAssertNil(sharing.facts.failure, "the menu does not repeat it")
    }

    func testAClosedPageStaysClosedWhenItsLinkComes() async throws {
        sharing.show(.form)
        sharing.makeLink(for: "Leo", lasting: 3_600)
        sharing.show(nil)
        await wait("the share") { !self.sharing.facts.shares.isEmpty }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(sharing.page)
    }

    func testMoreTimeCountsFromNowAndClosesItsPage() async throws {
        let robin = try await share("Robin")
        let shared = try XCTUnwrap(sharing.share(robin.id))
        var isDone = false
        sharing.onPageDone = { isDone = true }
        sharing.show(.moreTime(shared))
        sharing.giveTime(7_200, to: shared)
        await wait("more time") { isDone }
        let end = try XCTUnwrap(sharing.share(robin.id)?.endsAt.timeIntervalSinceNow)
        XCTAssertEqual(end, 7_200, accuracy: 30)
    }

    // MARK: - Telling

    func testARequestIsToldOfOnceWithoutItsCode() async throws {
        let priya = try await share("Priya")
        await ask(priya)
        _ = try await share("Leo")
        XCTAssertEqual(told, [.guest("Someone opened Priya's link")])
    }

    func testAFinishedWindowSilencesNoLaterRequest() async throws {
        let priya = try await share("Priya")
        await ask(priya)
        let shown = await code(of: priya.id)
        sharing.refuse(try XCTUnwrap(shown).waiting.id)
        await wait("the refusal") { self.sharing.letIn?.state == .refused }
        told = []
        let made = try engine.newLink(for: priya.id)
        await ask((priya.id, made.token), from: "priya again")
        await wait("the notification") { self.told == [.guest("Someone opened Priya's link")] }
    }

    func testWhatHappenedFollowsTheShareOnScreen() async throws {
        let robin = try await share("Robin")
        sharing.followActivity(of: robin.id)
        await wait("the log") { self.sharing.activity?.events.count == 1 }
        let shared = try XCTUnwrap(sharing.share(robin.id))
        sharing.show(.newLink(shared))
        sharing.makeNewLink(for: shared)
        await wait("the new link") { self.sharing.activity?.events.count == 2 }
        sharing.followActivity(of: nil)
        XCTAssertNil(sharing.activity)
    }

    // MARK: - Signing a browser in

    /// The requests the sign-in window shows now.
    private var signInsShown: [ShownSignIn] {
        if case .places(let places, _) = sharing.signIn?.state { return places.compactMap(\.shown) }
        return []
    }

    func testTheTwoNewestSignInsShowAndRefusingMovesToNoOtherByItself() async throws {
        for name in ["first", "second", "third"] {
            XCTAssertTrue(signIn.browser.ask(waiting: name, label: name, address: "203.0.113.\(name.count)"))
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        await wait("all") { self.sharing.facts.view?.signIns.count == 3 }
        sharing.openSignIn()
        await wait("the codes") { self.signInsShown.count == 2 }
        XCTAssertEqual(signInsShown.map(\.waiting.browser), ["third", "second"])
        sharing.refuseSignIn(signInsShown[0].waiting.id)
        await wait("the refusal") { self.signInsShown.map(\.waiting.browser) == ["second"] }
        XCTAssertTrue(signIn.browser.ask(waiting: "third", label: "third", address: "203.0.113.5"), "it asks again at once")
        await wait("it again") { self.sharing.facts.view?.signIns.count == 3 }
        sharing.showOtherSignIns()
        await wait("who waited before") { self.signInsShown.map(\.waiting.browser) == ["second", "first"] }
        guard case .signedIn = signIn.browser.submit(waiting: "first", typed: signInsShown[1].code) else { return XCTFail("the code is right") }
        await wait("the sign-in") { self.sharing.signIn?.state == .signedIn(browser: "first") }
        let browser = try XCTUnwrap(sharing.facts.view?.browsers.first)
        sharing.signOut(browser.id)
        await wait("the sign-out") { self.sharing.facts.view?.browsers.isEmpty == true }
    }

    func testClosingTheSignInWindowStopsItsCode() async throws {
        XCTAssertTrue(signIn.browser.ask(waiting: "mine", label: "Safari on Mac", address: "192.0.2.8"))
        await wait("the request") { self.sharing.facts.view?.signIns.count == 1 }
        sharing.openSignIn()
        await wait("the code") { self.signInsShown.count == 1 }
        let code = signInsShown[0].code
        XCTAssertFalse(sharing.facts.isLettingIn)
        sharing.closeCodes()
        try await Task.sleep(nanoseconds: 200_000_000)
        if case .signedIn = signIn.browser.submit(waiting: "mine", typed: code) { XCTFail("its window is closed") }
    }

    // MARK: - While the relay is off

    func testAListThatSaysNothingNewIsNotTold() async throws {
        _ = try await share("Robin")
        server.stop()
        await wait("the files") { self.sharing.facts.view.map { $0.page == nil } ?? false }
        var changes = 0
        sharing.onChange = { _ in changes += 1 }
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(changes, 0, "it is read every 50 ms here")
    }

    func testReadingTheFilesAgainAndAgainKeepsNoMemory() throws {
        server.stop()
        for name in ["Robin", "Priya", "Leo", "Ada", "Ben"] { _ = try engine.share(with: name, lasting: 3_600) }
        let reads = Reads()
        let feed = SharingFeed(directory: directory.path, request: .watch, retryDelay: 0) { reads.add() }
        feed.start()
        defer { feed.stop() }
        XCTAssertTrue(waitUntil(timeout: 30) { reads.count > 500 })
        let before = try Self.memoryUsed()
        XCTAssertTrue(waitUntil(timeout: 60) { reads.count > 3_500 })
        let kept = try Self.memoryUsed() - before
        XCTAssertLessThan(kept, 8_000_000, "3,000 reads kept about 20 MB without a pool")
    }

    private final class Reads: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func add() { lock.withLock { value += 1 } }
    }

    private static func memoryUsed() throws -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        XCTAssertEqual(result, KERN_SUCCESS)
        return Int(info.phys_footprint)
    }
}
