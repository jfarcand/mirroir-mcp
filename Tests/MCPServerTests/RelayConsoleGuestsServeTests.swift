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
// ABOUTME: The guests screens when serve is stopped, slow or has lost its files, and what was typed ahead of it.
// ABOUTME: Without serve a share can still be ended, and what could not be done is said.

import HelperLib
import XCTest
@testable import mirroir_mcp

final class RelayConsoleGuestsServeTests: GuestScreensTestCase {

    func testWithoutServeSharesCanBeEndedButNotMade() throws {
        _ = try share("Ada")
        try screen(with: "> Ada")
        server.stop()
        try screen(with: ShareOwnerService.needsServe, "Ada")
        XCTAssertFalse(keys().contains("n"))
        press(.character("x"))
        try screen(with: "The iPhone is shared with nobody.")
        try server.start()
        XCTAssertTrue(eventually { self.keys().contains("n") }, "it finds serve again by itself")
    }

    func testWithoutServeAnEndThatIsNotSavedSaysNothingHasEnded() throws {
        _ = try share("Ada")
        server.stop()
        try screen(with: ShareOwnerService.needsServe, "> Ada")
        try directory.setWrites(of: "shares.json", possible: false)
        try directory.setWritable(false)
        defer {
            try? directory.setWritable(true)
            try? directory.setWrites(of: "shares.json", possible: true)
        }
        press(.character("x"))
        try screen(with: ShareOwnerControl.nothingEnded, "> Ada")
        press(.character("s"), .character("y"))
        try screen(with: ShareOwnerControl.nothingEnded)
    }

    func testAListThatCannotBeReadWithoutServeIsRemovedByStopAll() throws {
        server.stop()
        let file = directory.file(SharingStateFile.sharesFileName)
        try Data("not a list".utf8).write(to: URL(fileURLWithPath: file))
        XCTAssertTrue(eventually { self.guests.panelRow()?.status == .fail })
        try screen(with: "The list of shares could not be read")
        press(.character("s"), .character("y"))
        try screen(with: "The iPhone is shared with nobody.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file))
    }

    func testWithoutServeTheListIsRightAtOnceAndNobodyWatches() throws {
        let ada = try share("Ada")
        _ = try share("Ben")
        let admitted = try engine.admit(browserHash: "b", label: "Safari on Mac", link: OAuthSecret.hash(ada.token), to: ada.id)
        let guest = GuestIdentity(share: ada.id, admission: try XCTUnwrap(admitted.admission).id)
        XCTAssertTrue(connections.connect(engine.watcher(for: guest, from: nil, page: nil)))
        XCTAssertTrue(engine.list().shares.contains(where: \.isWatching))
        XCTAssertEqual(SharingEngine(directory: directory.path, isServe: false).list().shares.filter(\.isWatching), [])
        server.stop()
        let alone = RelayConsoleGuests(directory: directory.path, retryDelay: 60, now: { Date() })
        defer { alone.stop() }
        alone.start()
        alone.open()
        guests.stop()
        guests = alone
        try screen(with: "Ada", "Ben")
        press(.character("x"))
        XCTAssertEqual(guests.snapshot().lines.filter { $0.kind == .row }.count, 1, "no wait for the next read of the files")
    }

    func testAServeThatNeverAnswersDoesNotHoldTheApp() throws {
        server.stop()
        let path = ShareSocketServer.path(in: directory.path)
        unlink(path)
        let listening = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(listening) }
        var address = try ApprovalSocket.address(of: path)
        let isBound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listening, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
        XCTAssertTrue(isBound && Darwin.listen(listening, 1) == 0)
        let asked = Date()
        XCTAssertThrowsError(try ShareSocketClient(directory: directory.path).perform(.list)) {
            XCTAssertEqual($0 as? ApprovalSocketError, .noAnswer)
        }
        XCTAssertLessThan(Date().timeIntervalSince(asked), TimeInterval(TimingConstants.sharingAnswerSeconds + 3))
    }

    func testAKeyTypedAheadDoesNotCloseALinkShownOnce() throws {
        let careful = RelayConsoleGuests(directory: directory.path, retryDelay: 0.05, now: { Date() })
        defer { careful.stop() }
        careful.start()
        careful.open()
        guests.stop()
        guests = careful
        try screen(with: "shared with nobody")
        press(.character("n"))
        type("Leo")
        press(.enter, .enter, .escape)
        try screen(with: "Leo's private link")
        Thread.sleep(forTimeInterval: TimingConstants.sharingLinkHoldSeconds)
        press(.enter)
        try screen(with: "Waiting for Leo")
    }

    func testThePanelSaysWhoWatchesAndWhoWaits() throws {
        XCTAssertNil(guests.panelRow())
        let (ada, ben) = (try share("Ada"), try share("Ben"))
        XCTAssertTrue(eventually { self.guests.panelRow()?.detail == "shared with 2 people, nobody is watching" })
        ask(ben.token)
        XCTAssertTrue(eventually { self.guests.panelRow() == .init(status: .wait, detail: "Ben is waiting: press g") })
        _ = ada
    }

    func testEscapeLeavesOnlyFromTheList() throws {
        try screen(with: "shared with nobody")
        press(.character("n"), .escape)
        XCTAssertFalse(guests.press(.escape))
    }

    func testAPastedLineBreakOrHiddenCharacterIsNeverInAName() {
        var typed = TypedText()
        for character in "A\u{202E}\u{7}d\u{1B}a" { typed.press(.character(character)) }
        XCTAssertEqual(typed.text, "Ada")
        for _ in 0..<100 { typed.press(.character("x")) }
        XCTAssertEqual(typed.text.count, TimingConstants.sharingMaxNameCharacters)
    }
}
