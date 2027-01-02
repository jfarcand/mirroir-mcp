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
// ABOUTME: Tests `mirroir-mcp share` and what `mirroir-mcp auth` does with sharing, against a real share.sock and without one.
// ABOUTME: `admit` and `approve` run their real terminal loops; the test types at a keyboard of its own and reads what is shown.

import HelperLib
import XCTest
@testable import mirroir_mcp

/// A keyboard and a screen for one command.
private final class ScriptedTerminal: @unchecked Sendable {
    private let lock = NSLock()
    private let typed = TerminalInbox<String?>()
    private var lines: [String] = []

    /// Everything shown so far.
    var screen: String { lock.withLock { lines.joined(separator: "\n") } }
    func show(_ text: String) { lock.withLock { lines.append(text) } }
    func type(_ line: String?) { typed.put(line) }
    func readLine() -> String? { typed.take() }

    /// Wait until `text` is shown.
    func waits(for text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(waitUntil { screen.contains(text) }, "not shown: \(text)\n\(screen)", file: file, line: line)
    }
}

final class ShareCommandTests: XCTestCase {

    private static let origin = "https://mac.example.com"
    private let directory = SharingDirectory()
    private let connections = StandInConnections()
    private var engine: SharingEngine!
    private var signIn: OwnerSignIn!
    private var server: ShareSocketServer!

    override func setUpWithError() throws { try serve() }

    override func tearDownWithError() throws {
        server.stop()
        try directory.remove()
    }

    private func serve() throws {
        let engine = SharingEngine(directory: directory.path, isServe: true)
        engine.watch(connections)
        signIn = OwnerSignIn(store: OwnerBrowserStore(directory: directory.path), changed: { engine.changed() })
        self.engine = engine
        server = ShareSocketServer(directory: directory.path, service: ShareOwnerService(
            engine: engine, signIn: signIn, origin: Self.origin))
        try server.start()
    }

    private func perform(_ line: String...) throws -> String {
        try ShareCommand.perform(try ShareCommand.parse(line), directory: directory.path)
    }

    /// Share with `name` and return the token of the link printed.
    private func add(_ name: String) throws -> String {
        let text = try perform("add", name)
        let url = try XCTUnwrap(text.split(whereSeparator: \.isWhitespace).first { $0.hasPrefix(Self.origin) })
        return try XCTUnwrap(URLComponents(string: String(url))?.queryItems?.first { $0.name == GuestPath.tokenItem }?.value)
    }

    private func ask(_ token: String, browser: String = "b", address: String = "192.0.2.61") {
        _ = engine.ask(link: token, browser: browser, label: "Firefox on Windows", address: address)
    }

    /// Run `body` beside the test and wait for its exit code.
    private func exitCode(_ terminal: ScriptedTerminal, _ body: @escaping @Sendable () throws -> Int32,
                          while act: () throws -> Void) throws -> Int32? {
        let codes = Collected<Int32>()
        Thread { codes.add((try? body()) ?? -1) }.start()
        try act()
        _ = waitUntil { !codes.values.isEmpty }
        // A loop that did not end by itself ends with its input.
        terminal.type(nil)
        return codes.values.first
    }

    private func admit(_ name: String, _ terminal: ScriptedTerminal, while act: () throws -> Void) throws -> Int32? {
        let path = directory.path
        return try exitCode(terminal, {
            try ShareAdmitTerminal.run(name: name, directory: path, readLine: { terminal.readLine() },
                                       show: { terminal.show($0) }, discardTyped: {})
        }, while: act)
    }

    // MARK: - The command line

    func testWhatIsTypedIsReadExactly() throws {
        XCTAssertEqual(try ShareCommand.parse(["add", "Priya"]), .add(name: "Priya", seconds: 8 * 3_600))
        XCTAssertEqual(try ShareCommand.parse(["add", "--for", "2d", "Priya N"]), .add(name: "Priya N", seconds: 2 * 86_400))
        XCTAssertEqual(try ShareCommand.parse(["extend", "Priya", "--for", "30m"]), .extend(name: "Priya", seconds: 1_800))
        XCTAssertEqual(try ShareCommand.parse(["end", "Priya"]), .end(name: "Priya"))
        XCTAssertEqual(try ShareCommand.parse(["stop"]), .stop)
        for bad in [[], ["add"], ["add", "Priya", "N"], ["add", "Priya", "--for"], ["add", "Priya", "--for", "8"],
                    ["add", "Priya", "--for", "0h"], ["add", "Priya", "--for", "31d"], ["add", "Priya", "--for", "99999999999999999999d"],
                    ["end"], ["end", "--all"], ["list", "x"], ["stop", "now"], ["revoke", "Priya"]] {
            XCTAssertThrowsError(try ShareCommand.parse(bad), "\(bad)") { XCTAssertTrue($0 is CLIArgumentError) }
        }
        XCTAssertEqual(ShareCommand.run(arguments: ["add"], directory: directory.path), CLIDispatch.usageExitCode)
        XCTAssertEqual(ShareCommand.run(arguments: ["end", "Nobody"], directory: directory.path), 1)
    }

    func testANameIsQuotedForAShell() {
        XCTAssertEqual(ShareAdmitPrompt.quoted("Zoé"), "Zoé")
        XCTAssertEqual(ShareAdmitPrompt.quoted("Priya N"), "'Priya N'")
        XCTAssertEqual(ShareAdmitPrompt.quoted("O'Neil; rm"), "'O'\\''Neil; rm'")
        XCTAssertEqual(ShareAdmitPrompt.quoted("-x"), "'-x'")
    }

    // MARK: - Sharing

    func testAShareIsMadeListedGivenTimeAndEnded() throws {
        XCTAssertEqual(try perform("list"), "The iPhone is shared with nobody.")
        let token = try add("Priya")
        XCTAssertTrue(try perform("list").contains("Priya"))
        XCTAssertFalse(try perform("list").contains(token), "a link is shown once")
        XCTAssertTrue(try perform("extend", "priya", "--for", "2d").hasPrefix("Priya can watch until "))
        XCTAssertThrowsError(try perform("extend", "Priya", "--for", "1h")) {
            XCTAssertEqual($0.localizedDescription, "The share already lasts longer than that.")
        }
        XCTAssertThrowsError(try perform("add", "PRIYA"))
        XCTAssertTrue(try perform("end", "priya").hasPrefix("Priya's share has ended."))
        XCTAssertThrowsError(try perform("end", "Priya")) {
            XCTAssertEqual($0 as? ShareCommand.Failure, .noSuchPerson("Priya"))
        }
        _ = try add("Robin")
        _ = try add("Marcus")
        XCTAssertTrue(try perform("stop").hasPrefix("Every share has ended."))
        XCTAssertEqual(try perform("stop"), "The iPhone was shared with nobody.")
    }

    func testWithoutServeSharesAreListedAndEndedButNotMade() throws {
        _ = try add("Priya")
        server.stop()
        XCTAssertTrue(try perform("list").contains("Priya"))
        XCTAssertThrowsError(try perform("add", "Robin")) {
            XCTAssertEqual($0.localizedDescription, ShareOwnerService.needsServe)
        }
        XCTAssertThrowsError(try ShareAdmitTerminal.run(name: "Priya", directory: directory.path, readLine: { nil })) {
            XCTAssertEqual($0.localizedDescription, ShareOwnerService.needsServe)
        }
        XCTAssertTrue(try perform("end", "Priya").hasPrefix("Priya's share has ended."))
        XCTAssertEqual(try perform("list"), "The iPhone is shared with nobody.")
    }

    func testWithoutServeAnEndThatCannotBeSavedSaysNothingHasEnded() throws {
        _ = try add("Priya")
        server.stop()
        try directory.setWrites(of: "shares.json", possible: false)
        try directory.setWritable(false)
        defer {
            try? directory.setWritable(true)
            try? directory.setWrites(of: "shares.json", possible: true)
        }
        for command in [["end", "Priya"], ["stop"]] {
            XCTAssertThrowsError(try ShareCommand.perform(try ShareCommand.parse(command), directory: directory.path)) {
                XCTAssertEqual($0.localizedDescription, ShareOwnerControl.nothingEnded)
            }
        }
        XCTAssertTrue(try perform("list").contains("Priya"))
    }

    func testStoppingManyConnectionsThatDoNotCloseAnswersInTime() throws {
        for number in 1...TimingConstants.sharingMaxShares {
            let (share, token) = try engine.share(with: "Guest \(number)", lasting: 3_600)
            let admitted = try engine.admit(browserHash: "b\(number)", label: "", link: OAuthSecret.hash(token), to: share.id)
            let guest = GuestIdentity(share: share.id, admission: try XCTUnwrap(admitted.admission).id)
            XCTAssertTrue(connections.connect(engine.watcher(for: guest, from: nil, page: nil)))
        }
        connections.ignoresCuts = true
        XCTAssertTrue(try perform("stop").contains("The connection is still closing."))
        XCTAssertEqual(engine.list().shares, [])
    }

    // MARK: - Letting someone in

    func testTheOwnerSeesTheMarkAndTheCodeUntilTheGuestIsIn() throws {
        let token = try add("Priya")
        let terminal = ScriptedTerminal()
        let code = try admit("priya", terminal) {
            terminal.waits(for: "Waiting for Priya")
            ask(token)
            terminal.waits(for: "Read this code only to Priya")
            let window = engine.desk.open(try XCTUnwrap(engine.list().shares.first).id)
            defer { engine.desk.close(window) }
            let shown = try XCTUnwrap(engine.desk.shown(in: window))
            XCTAssertTrue(terminal.screen.contains(shown.mark))
            XCTAssertTrue(terminal.screen.contains(GuestCode.display(shown.code)))
            XCTAssertTrue(terminal.screen.contains("192.0.2.61, as reported"))
            _ = engine.submit(browser: "b", typed: "1", label: "", address: "")
            terminal.waits(for: "1 wrong code so far")
            terminal.type("yes")
            terminal.waits(for: "nothing is typed here")
            guard case .letIn = engine.submit(browser: "b", typed: shown.code, label: "Firefox on Windows", address: "") else {
                return XCTFail("let in")
            }
            terminal.waits(for: "Priya is in")
        }
        XCTAssertEqual(code, 0)
    }

    func testRefusingCancelsTheLinkAndTheShareStays() throws {
        let token = try add("Priya")
        let terminal = ScriptedTerminal()
        let code = try admit("Priya", terminal) {
            ask(token)
            terminal.waits(for: "Read this code only to Priya")
            terminal.type("no")
            terminal.waits(for: "Refused, and the link is cancelled.")
        }
        XCTAssertEqual(code, 0)
        XCTAssertTrue(try perform("list").contains("Needs a new link"))
        let again = ScriptedTerminal()
        XCTAssertEqual(try admit("Priya", again) { again.waits(for: "Priya needs a new link") }, 1)
        XCTAssertTrue(try perform("link", "Priya").contains(Self.origin))
    }

    func testTwoBrowsersTooManyCodesAndAnEndStopTheWait() throws {
        let token = try add("Priya")
        let two = ScriptedTerminal()
        XCTAssertEqual(try admit("Priya", two) {
            ask(token)
            two.waits(for: "Read this code")
            ask(token, browser: "other", address: "203.0.113.45")
            two.waits(for: "Two browsers opened this link")
        }, 1)
        XCTAssertTrue(two.screen.contains("203.0.113.45"))

        let robin = try add("Robin")
        let many = ScriptedTerminal()
        XCTAssertEqual(try admit("Robin", many) {
            ask(robin)
            many.waits(for: "Read this code")
            for _ in 0..<TimingConstants.sharingMaxWrongCodes { _ = engine.submit(browser: "b", typed: "1", label: "", address: "") }
            many.waits(for: "Too many wrong codes")
        }, 1)

        _ = try add("Marcus")
        let ended = ScriptedTerminal()
        XCTAssertEqual(try admit("Marcus", ended) {
            ended.waits(for: "Waiting for Marcus")
            _ = try perform("end", "Marcus")
            ended.waits(for: "Marcus's share has ended.")
        }, 1)
    }

    func testTheCodeStopsWorkingWhenTheCommandStops() throws {
        let token = try add("Priya")
        let terminal = ScriptedTerminal()
        var code = ""
        XCTAssertEqual(try admit("Priya", terminal) {
            ask(token)
            terminal.waits(for: "Read this code")
            let window = engine.desk.open(try XCTUnwrap(engine.list().shares.first).id)
            code = try XCTUnwrap(engine.desk.shown(in: window)).code
            engine.desk.close(window)
            terminal.type(nil)
            terminal.waits(for: "Nobody was let in.")
        }, 1)
        XCTAssertTrue(waitUntil {
            if case .letIn = engine.submit(browser: "other", typed: code, label: "", address: "") { return false }
            return true
        })
        let id = try XCTUnwrap(engine.list().shares.first).id
        XCTAssertNotNil(engine.desk.waiting(for: id), "the guest still waits")
    }

    // MARK: - auth

    private func askToSignIn(_ browser: String = "w") {
        XCTAssertTrue(signIn.browser.ask(waiting: browser, label: "Safari on iPad", address: "192.0.2.8"))
    }

    private func approve(_ terminal: ScriptedTerminal, while act: () throws -> Void) throws -> Int32? {
        let approvals = try ApprovalSocketDirectory.make()
        defer { try? FileManager.default.removeItem(atPath: approvals) }
        let fixture = try OAuthTestServer()
        let socket = ApprovalSocketServer(path: ApprovalSocket.path(in: approvals), owner: fixture.approvals.desk.owner)
        try socket.start()
        defer { socket.stop() }
        let (path, sharing) = (ApprovalSocket.path(in: approvals), directory.path)
        return try exitCode(terminal, {
            ApprovalTerminal.run(opener: ApprovalSocketClient(path: path), sharing: ShareSocketClient(directory: sharing),
                                 readLine: { terminal.readLine() }, show: { terminal.show($0) }, discardTyped: {})
        }, while: act)
    }

    func testApproveShowsASignInUntilItsCodeIsTyped() throws {
        let terminal = ScriptedTerminal()
        let code = try approve(terminal) {
            terminal.waits(for: "Waiting for an application")
            askToSignIn()
            terminal.waits(for: "A browser asks to sign in as you")
            let window = signIn.desk.open()
            defer { signIn.desk.close(window) }
            let shown = try XCTUnwrap(signIn.desk.shown(in: window).first).code
            XCTAssertTrue(terminal.screen.contains(ApprovalCode.display(shown)))
            guard case .signedIn = signIn.browser.submit(waiting: "w", typed: shown) else { return XCTFail("signed in") }
            engine.changed()
            terminal.waits(for: "Signed in as you: Safari on iPad")
        }
        XCTAssertEqual(code, 0)
    }

    func testApproveRefusesASignInWithNo() throws {
        let terminal = ScriptedTerminal()
        let code = try approve(terminal) {
            askToSignIn()
            terminal.waits(for: "A browser asks to sign in as you")
            terminal.type("no")
            terminal.waits(for: "Refused 1 sign-in.")
        }
        XCTAssertEqual(code, 0)
        XCTAssertEqual(signIn.desk.waiting(), [])
        XCTAssertEqual(signIn.store.all(), [])
    }

    func testAuthListsAndSignsOutBrowsersAndRevokeAllEndsSharing() throws {
        let oauth = NSTemporaryDirectory() + "auth-sharing-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: oauth) }
        func auth(_ action: AuthCommand.Action) throws -> String {
            try AuthCommand.perform(action, directory: oauth, sharing: directory.path)
        }
        func signInABrowser(_ waiting: String) throws -> UUID {
            askToSignIn(waiting)
            let window = signIn.desk.open()
            defer { signIn.desk.close(window) }
            _ = signIn.browser.submit(waiting: waiting, typed: try XCTUnwrap(signIn.desk.shown(in: window).first).code)
            return try XCTUnwrap(signIn.store.all().last).id
        }
        let first = try signInABrowser("one")
        XCTAssertTrue(try auth(.listGrants).contains("\(first.uuidString.lowercased())  Safari on iPad"))
        XCTAssertTrue(try auth(.revoke(grantID: first.uuidString.lowercased())).hasPrefix("Signed out browser"))
        XCTAssertEqual(signIn.store.all(), [])
        XCTAssertThrowsError(try auth(.revoke(grantID: first.uuidString))) {
            XCTAssertEqual($0 as? AuthCommand.Failure, .noSuchGrant(first.uuidString))
        }

        _ = try signInABrowser("two")
        _ = try add("Priya")
        _ = try AuthCommand.perform(.revoke(grantID: nil), directory: oauth)
        XCTAssertEqual(engine.list().shares.count, 1, "the app's own Remove is about applications only")
        XCTAssertTrue(try auth(.revoke(grantID: nil)).contains("Every share has ended."))
        XCTAssertEqual(engine.list().shares, [])
        XCTAssertEqual(signIn.store.all(), [])
    }

    func testWithoutServeAListThatCannotBeReadIsEndedAndBrowsersAreSignedOut() throws {
        let oauth = NSTemporaryDirectory() + "auth-sharing-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: oauth) }
        _ = try add("Priya")
        askToSignIn("one")
        let window = signIn.desk.open()
        _ = signIn.browser.submit(waiting: "one", typed: try XCTUnwrap(signIn.desk.shown(in: window).first).code)
        signIn.desk.close(window)
        server.stop()
        let file = directory.file(SharingStateFile.sharesFileName)
        try Data("{".utf8).write(to: URL(fileURLWithPath: file))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
        XCTAssertTrue(try AuthCommand.perform(.listGrants, directory: oauth, sharing: directory.path).contains("Safari on iPad"))
        _ = try AuthCommand.perform(.revoke(grantID: nil), directory: oauth, sharing: directory.path)
        XCTAssertEqual(OwnerBrowserStore(directory: directory.path).all(), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file))
        XCTAssertEqual(try perform("list"), "The iPhone is shared with nobody.")
    }

    func testWithoutServeWhatIsTooOldAboutAGuestLeavesTheFile() throws {
        let long = Date(timeIntervalSinceNow: -15 * 86_400)
        server.stop()
        let log = ShareLog(directory: directory.path, isServe: true, retentionDays: 14, now: { long })
        let share = Share(id: ShareID(), name: "Robin Ashdown", createdAt: long, endsAt: long + 60, links: [], admission: nil)
        _ = log.match([share], isKnown: { _ in true })
        log.end(share, ShareEnding(at: long, cause: .mac))
        log.save()
        let file = directory.file(SharingStateFile.logFileName)
        XCTAssertTrue(try String(contentsOfFile: file, encoding: .utf8).contains("Robin Ashdown"))
        XCTAssertEqual(try perform("list"), "The iPhone is shared with nobody.")
        XCTAssertFalse(try String(contentsOfFile: file, encoding: .utf8).contains("Robin Ashdown"))
    }

    func testNobodyIsSaidUnknownWhileTheListCannotBeRead() throws {
        _ = try perform("add", "Robin")
        server.stop()
        try PrivateFile.replace(path: directory.file(SharingStateFile.sharesFileName), data: Data("{".utf8))
        for words in [["end", "Robin"], ["extend", "Robin"], ["link", "Robin"]] {
            XCTAssertThrowsError(try ShareCommand.perform(try ShareCommand.parse(words), directory: directory.path)) {
                XCTAssertEqual($0.localizedDescription, ShareCommandText.notDone, words[0])
            }
        }
    }
}
