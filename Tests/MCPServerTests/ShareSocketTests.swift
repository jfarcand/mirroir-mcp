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
// ABOUTME: Tests share.sock end to end over a real socket: commands, several watchers, codes that live with their window.
// ABOUTME: Also what the commands do when no serve answers: what cuts works on the files, what opens is refused.

import HelperLib
import XCTest
@testable import mirroir_mcp

final class ShareSocketTests: XCTestCase {

    private static let origin = "https://mac.example.com"
    private let directory = SharingDirectory()
    private let connections = StandInConnections()
    private var engine: SharingEngine!
    private var signIn: OwnerSignIn!
    private var server: ShareSocketServer!
    private var client: ShareSocketClient { ShareSocketClient(directory: directory.path) }

    override func setUpWithError() throws {
        let engine = try SharingEngine(directory: directory.path, isServe: true)
        engine.watch(connections)
        signIn = OwnerSignIn(store: OwnerBrowserStore(directory: directory.path), changed: { engine.changed() })
        self.engine = engine
        server = ShareSocketServer(directory: directory.path, service: ShareOwnerService(
            engine: engine, signIn: signIn, origin: Self.origin))
        try server.start()
    }

    override func tearDownWithError() throws {
        server.stop()
        try directory.remove()
    }

    /// An open request, closed after a while, so that a push that never comes fails its test and does not hang it.
    private func open(_ request: ShareRequest) throws -> ShareSocketClient.Channel {
        let channel = try client.open(request)
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { channel.close() }
        return channel
    }

    /// Share with `name` as the command does it. Returns the share and the link's token.
    private func share(_ name: String) throws -> (id: ShareID, token: String) {
        guard case .link(name, let url, _) = try client.perform(.share(name: name, seconds: 3_600)) else {
            throw ApprovalSocketError.malformed
        }
        let items = URLComponents(string: url)?.queryItems
        let id = try XCTUnwrap(engine.list().shares.first { $0.name == name }).id
        return (id, try XCTUnwrap(items?.first { $0.name == GuestPath.tokenItem }?.value))
    }

    private func view(_ reply: ShareReply?) throws -> SharingView {
        guard case .view(let view) = reply else { throw ApprovalSocketError.malformed }
        return view
    }

    private func ask(_ token: String, from browser: String = "priya") {
        _ = engine.ask(link: token, browser: browser, label: "Firefox", address: "192.0.2.61")
    }

    // MARK: - Commands

    func testALinkLeadsToThisMacAndIsInNoList() throws {
        let priya = try share("Priya")
        let listed = try client.perform(.list)
        XCTAssertEqual(try view(listed).list.shares.map(\.name), ["Priya"])
        XCTAssertEqual(try view(listed).page, Self.origin + "/owner/sharing")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(listed), as: UTF8.self).contains(priya.token))
        guard case .link(_, let url, _) = try client.perform(.newLink(priya.id)) else { return XCTFail("a new link") }
        XCTAssertTrue(url.hasPrefix(Self.origin + "/share?t="))
        XCTAssertFalse(url.contains(priya.token))
    }

    func testWhatCannotBeDoneSaysWhy() throws {
        _ = try share("Priya")
        XCTAssertEqual(try client.perform(.share(name: "priya", seconds: 60)),
                       .refused("The iPhone is already shared with Priya. Use another name."))
        XCTAssertEqual(try client.perform(.end(ShareID())), .gone)
        XCTAssertEqual(try client.perform(.refuse(UUID())), .gone)
        XCTAssertEqual(try client.perform(.signOut(UUID())), .gone)
        let admit = try open(.admit(ShareID()))
        XCTAssertEqual(try admit.next(), .gone)
    }

    func testEndAndStopAllAnswerWithWhatHappened() throws {
        let (priya, _) = (try share("Priya"), try share("Robin"))
        guard case .ended(let one) = try client.perform(.end(priya.id)) else { return XCTFail("it ended") }
        XCTAssertEqual(one.shares.map(\.name), ["Priya"])
        XCTAssertEqual(one.shares.first?.ending.cause, .mac)
        guard case .ended(let all) = try client.perform(.endAll) else { return XCTFail("they ended") }
        XCTAssertEqual(all.shares.map(\.name), ["Robin"])
        XCTAssertEqual(try view(client.perform(.list)).list.shares, [])
    }

    // MARK: - Watching

    func testSeveralWatchersGetTheListAtOnceEmptyOrNotAndEachChange() throws {
        let (app, terminal) = (try open(.watch), try open(.watch))
        XCTAssertEqual(try view(app.next()).list.shares, [])
        XCTAssertEqual(try view(terminal.next()).list.shares, [])
        let priya = try share("Priya")
        for channel in [app, terminal] { XCTAssertEqual(try view(channel.next()).list.shares.map(\.name), ["Priya"]) }
        ask(priya.token)
        for channel in [app, terminal] { XCTAssertNotNil(try view(channel.next()).list.shares.first?.waiting) }
        app.close()
        _ = try client.perform(.end(priya.id))
        XCTAssertEqual(try view(terminal.next()).list.shares, [])
    }

    func testOneWatcherTooManyIsToldSo() throws {
        let all = try (0..<TimingConstants.sharingMaxSocketConnections).map { _ in try open(.watch) }
        for channel in all { _ = try channel.next() }
        XCTAssertEqual(try open(.list).next(), .busy)
        all.first?.close()
        XCTAssertTrue(eventually { (try? self.open(.list).next()).flatMap { $0 } != .busy })
    }

    // MARK: - Codes

    func testTheCodeOfAGuestWorksWhileItsWindowIsOpen() throws {
        let priya = try share("Priya")
        let window = try open(.admit(priya.id))
        XCTAssertEqual(try window.next(), .admission(nil))
        ask(priya.token)
        guard case .admission(let shown?) = try window.next() else { return XCTFail("somebody waits") }
        XCTAssertEqual(shown.code.count, 7, "in two groups, as it is read out")
        // With every other place taken, one is free again only once serve is done with the closed window.
        let others = try (1..<TimingConstants.sharingMaxSocketConnections).map { _ in try open(.watch) }
        for channel in others { _ = try channel.next() }
        XCTAssertEqual(try open(.list).next(), .busy)
        window.close()
        XCTAssertTrue(eventually { (try? self.open(.list).next()).flatMap { $0 } != .busy })
        XCTAssertFalse(type(shown.code), "closed, it lets nobody in")
        others.forEach { $0.close() }
        XCTAssertTrue(eventually { (try? self.open(.list).next()).flatMap { $0 } != .busy })
        let again = try open(.admit(priya.id))
        guard case .admission(let same?) = try again.next() else { return XCTFail("it still waits") }
        XCTAssertEqual(same.code, shown.code)
        XCTAssertTrue(type(same.code))
        XCTAssertEqual(try again.next(), .admission(nil))
    }

    private func type(_ code: String) -> Bool {
        if case .letIn = engine.submit(browser: "priya", typed: code, label: "Firefox", address: "192.0.2.61") { return true }
        return false
    }

    func testASignInCodeIsShownOnlyWhereItWasAskedForAndSignsThatBrowserIn() throws {
        let list = try open(.watch)
        _ = try list.next()
        XCTAssertTrue(signIn.browser.ask(waiting: "cookie", label: "Chrome on Mac", address: "192.0.2.8"))
        let listed = try list.next()
        XCTAssertEqual(try view(listed).signIns.map(\.browser), ["Chrome on Mac"])
        let window = try open(.signIns)
        guard case .signIns(let shown) = try window.next(), let one = shown.first else { return XCTFail("one waits") }
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(listed), as: UTF8.self).contains(one.code))
        guard case .signedIn(let cookie) = signIn.browser.submit(waiting: "cookie", typed: one.code) else {
            return XCTFail("the code is right")
        }
        XCTAssertEqual(try window.next(), .signIns([]))
        let id = try XCTUnwrap(signIn.browser.browser(presenting: cookie)).id
        XCTAssertEqual(try client.perform(.signOut(id)), .done)
        XCTAssertNil(signIn.browser.browser(presenting: cookie))
    }

    // MARK: - Without serve

    func testWithoutServeWhatCutsWorksAndWhatOpensIsRefused() throws {
        let (priya, robin) = (try share("Priya"), try share("Robin"))
        server.stop()
        let control = ShareOwnerControl(directory: directory.path)
        XCTAssertEqual(try view(control.perform(.list)).list.shares.count, 2)
        for request in [ShareRequest.share(name: "Leo", seconds: 60), .newLink(priya.id), .moreTime(priya.id, seconds: 9_999),
                        .admit(priya.id), .signIns] {
            XCTAssertEqual(try control.perform(request), .refused(ShareOwnerService.needsServe))
        }
        guard case .ended(let one) = try control.perform(.end(priya.id)) else { return XCTFail("it ended") }
        XCTAssertEqual(one.outcome, .ended)
        guard case .ended = try control.perform(.endAll) else { return XCTFail("they ended") }
        XCTAssertTrue(eventually {
            self.engine.tick()
            return self.engine.registry.share(priya.id) == nil && self.engine.registry.share(robin.id) == nil
        }, "a serve whose socket is not there sees it too")
    }

    private func eventually(_ condition: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: 5)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return condition()
    }
}
