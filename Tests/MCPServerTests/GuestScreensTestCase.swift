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
// ABOUTME: The guests screens of the terminal app, opened on a real serve socket, and how a test reads and types on them.
// ABOUTME: Every screen read here is also read by the linked Rust library, which refuses a field it does not know.

import HelperLib
import XCTest
@testable import mirroir_mcp

class GuestScreensTestCase: XCTestCase {

    typealias Line = RelayConsoleSnapshot.GuestLine
    let directory = SharingDirectory()
    let connections = StandInConnections()
    var engine: SharingEngine!
    var signIn: OwnerSignIn!
    var server: ShareSocketServer!
    var guests: RelayConsoleGuests!

    override func setUpWithError() throws {
        let engine = try SharingEngine(directory: directory.path, isServe: true)
        engine.watch(connections)
        signIn = OwnerSignIn(store: OwnerBrowserStore(directory: directory.path), changed: { engine.changed() })
        self.engine = engine
        server = ShareSocketServer(directory: directory.path, service: ShareOwnerService(
            engine: engine, signIn: signIn, origin: "https://mac.example.com"))
        try server.start()
        guests = RelayConsoleGuests(directory: directory.path, retryDelay: 0.05, linkHold: 0, now: { Date() })
        guests.start()
        guests.open()
    }

    override func tearDownWithError() throws {
        guests.stop()
        server.stop()
        try directory.remove()
    }

    // MARK: - Reading the screen

    func text(_ drawn: RelayConsoleSnapshot.Guests) -> String {
        drawn.lines.map { line in
            [line.selected == true ? ">" : nil, line.label, line.name, line.state, line.since, line.until, line.text, line.value]
                .compactMap { $0 }.joined(separator: " ")
        }.joined(separator: "\n")
    }

    func keys() -> [String] { guests.snapshot().keys.map(\.key) }

    /// The screen once it holds every one of `words`, and as the library reads it.
    @discardableResult
    func screen(with words: String..., file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let deadline = Date(timeIntervalSinceNow: 5)
        var drawn = guests.snapshot()
        while !words.allSatisfy(text(drawn).contains), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
            drawn = guests.snapshot()
        }
        for word in words { XCTAssertTrue(text(drawn).contains(word), "lacks \(word):\n\(text(drawn))", file: file, line: line) }
        try readByTheLibrary(drawn, file: file, line: line)
        return text(drawn)
    }

    private func readByTheLibrary(_ drawn: RelayConsoleSnapshot.Guests, file: StaticString, line: UInt) throws {
        #if RELAY_TUI
        var snapshot = RelayConsoleSnapshot(screen: .guests)
        snapshot.guests = drawn
        // It reads the snapshot before it looks for an open terminal.
        XCTAssertThrowsError(try RelayTUIDisplay().draw(try snapshot.json()), file: file, line: line) {
            XCTAssertEqual($0 as? RelayConsoleDisplayError, .notOpen, file: file, line: line)
        }
        #endif
    }

    func press(_ keys: RelayConsoleKey...) { for key in keys { XCTAssertTrue(guests.press(key)) } }
    func type(_ text: String) { for character in text { press(.character(character)) } }

    func share(_ name: String) throws -> (id: ShareID, token: String) {
        let made = try engine.share(with: name, lasting: 3_600)
        return (made.share.id, made.token)
    }

    func ask(_ token: String, from browser: String = "priya", _ label: String = "Firefox on Windows") {
        _ = engine.ask(link: token, browser: browser, label: label, address: "198.51.100.61")
    }

    func submit(_ code: String, from browser: String = "priya") -> Bool {
        if case .letIn = engine.submit(browser: browser, typed: code, label: "Firefox on Windows", address: "") { return true }
        return false
    }

    /// The values to read out on screen: the mark, then the code.
    func steps() -> [String] { guests.snapshot().lines.filter { $0.kind == .step }.compactMap(\.value) }

    func selected() -> String? { guests.snapshot().lines.first { $0.selected == true }?.name }

    func eventually(_ condition: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: 5)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return condition()
    }
}
