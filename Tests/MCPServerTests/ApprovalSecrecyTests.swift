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
// ABOUTME: A marked approval code goes through a whole approval, over the real socket and the real prompt: the terminal
// ABOUTME: shows it, and every other output is searched for it: the log file, the state files, every page and redirect.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class ApprovalSecrecyTests: XCTestCase {

    /// The code of the request that is approved, and of one that is left waiting.
    private static let approvedCode = "ZXWVTSRQ"
    private static let waitingCode = "QRKLMNPB"
    /// A wrong code the owner types first.
    private static let wrongCode = "BCDF-GHJK"

    /// Records every reply serve sends on the real socket.
    private final class RecordingOpener: ApprovalChannelOpening, @unchecked Sendable {
        // @unchecked Sendable: `replies` is a locked collection.
        let opener: ApprovalSocketClient
        let replies = Collected<ApprovalReply>()

        init(path: String) { opener = ApprovalSocketClient(path: path) }

        func open() throws -> any ApprovalChannel { Channel(inner: try opener.open(), replies: replies) }

        private struct Channel: ApprovalChannel {
            let inner: any ApprovalChannel
            let replies: Collected<ApprovalReply>

            func send(_ request: ApprovalRequest) throws { try inner.send(request) }
            func receive() throws -> ApprovalReply? {
                let reply = try inner.receive()
                if let reply { replies.add(reply) }
                return reply
            }
            func close() { inner.close() }
        }
    }

    /// The keyboard: gives a line when the test types one, and waits otherwise.
    private final class Keyboard: @unchecked Sendable {
        // @unchecked Sendable: `lines` is guarded by `lock`.
        private let lock = NSLock()
        private var lines: [String?] = []
        private let typed = DispatchSemaphore(value: 0)

        func type(_ line: String?) {
            lock.withLock { lines.append(line) }
            typed.signal()
        }

        func readLine() -> String? {
            typed.wait()
            return lock.withLock { lines.removeFirst() }
        }
    }

    private var fixture: OAuthTestServer!
    private var socket: ApprovalSocketServer?
    private var socketDirectory = ""

    override func setUpWithError() throws {
        fixture = try OAuthTestServer()
        socketDirectory = try ApprovalSocketDirectory.make()
    }

    override func tearDown() {
        socket?.stop()
        try? FileManager.default.removeItem(atPath: socketDirectory)
        fixture = nil
    }

    private func files(under root: String) -> [(source: String, text: String)] {
        guard let walker = FileManager.default.enumerator(atPath: root) else { return [] }
        return walker.compactMap { $0 as? String }.compactMap { path in
            FileManager.default.contents(atPath: root + "/" + path).map {
                ("the file \(path)", String(decoding: $0, as: UTF8.self))
            }
        }
    }

    /// Every way `secret` might be written: as drawn, as shown, in either case, and encoded.
    private func leaks(of secret: String, in text: String) -> [String] {
        let forms = Set([secret, ApprovalCode.display(secret), secret.replacingOccurrences(of: "-", with: "")])
        return forms.flatMap { form in
            [form, form.lowercased(), form.uppercased()].flatMap { SecretSearch.leaks(of: $0, in: text) }
                + (text.lowercased().contains(form.lowercased()) ? ["text in another case"] : [])
        }
    }

    func testAnApprovalCodeReachesTheTerminalAndNoLogFilePageOrRedirect() throws {
        // The desk's lines go to the production log writer too, so the log file is among the outputs.
        fixture.approvals.log.alsoWrite { DebugLog.record("oauth", $0) }
        fixture.approvals.bytes.script([Self.approvedCode, Self.waitingCode])
        let path = ApprovalSocket.path(in: socketDirectory)
        let server = ApprovalSocketServer(path: path, owner: fixture.approvals.desk.owner)
        try server.start()
        socket = server

        let opener = RecordingOpener(path: path)
        let keyboard = Keyboard()
        let shown = Collected<String>()
        let ended = Collected<Int32>()
        Thread {
            ended.add(ApprovalTerminal.run(opener: opener, readLine: { keyboard.readLine() },
                                           show: { shown.add($0) }, discardTyped: {}))
        }.start()
        XCTAssertTrue(waitUntil { opener.replies.values.contains(.waiting(seconds: TimingConstants.oauthApprovalWaitSeconds)) })

        // Two applications ask; each browser is sent to its page, which asks for the code.
        var answers: [(source: String, text: String)] = []
        func note(_ source: String, _ response: HTTPResponse) {
            answers.append((source, "\(response.status) \(response.headers) "
                + String(decoding: response.body, as: UTF8.self)))
        }
        let first = fixture.get(OAuthMetadata.authorizePath, query: OAuthTestServer.authorizeParameters())
        let second = fixture.get(OAuthMetadata.authorizePath, query: OAuthTestServer.authorizeParameters(),
                                 peer: PeerAddress(host: "198.51.100.9"))
        note("the redirect to the first page", first)
        note("the redirect to the second page", second)
        let handle = try XCTUnwrap(OAuthTestServer.handle(in: first))
        let other = try XCTUnwrap(OAuthTestServer.handle(in: second))
        note("the first page", fixture.follow(first))
        note("the second page", fixture.follow(second))

        // The owner reads the list on the terminal, then types on the page a wrong code, then the right one in lower case.
        XCTAssertTrue(waitUntil { shown.values.joined().contains("198.51.100.9") }, "\(shown.values)")
        let terminal = shown.values.joined()
        XCTAssertTrue(terminal.contains(ApprovalCode.display(Self.approvedCode))
                      && terminal.contains(ApprovalCode.display(Self.waitingCode)), "the terminal shows each code")
        let sent = { (typed: String) in
            self.fixture.server.respond(to: ApprovalPageText.submission(handle: handle, typed: typed),
                                        peer: OAuthTestServer.peer)
        }
        note("the page after a wrong code", sent(Self.wrongCode))
        note("the page after the right code", sent(ApprovalCode.display(Self.approvedCode).lowercased()))
        XCTAssertTrue(waitUntil { ended.values == [0] }, "\(shown.values)")
        keyboard.type(nil)

        let collected = fixture.get(OAuthMetadata.approvalPath, query: [OAuthApprovalEndpoint.handleParameter: handle])
        XCTAssertEqual(collected.status, 303)
        XCTAssertNotNil(try OAuthTestServer.redirectParameters(collected)["code"])
        note("the redirect to the application", collected)
        note("the page of the request left waiting, after the wait ended",
             fixture.get(OAuthMetadata.approvalPath, query: [OAuthApprovalEndpoint.handleParameter: other]))
        note("the page of a collected request",
             fixture.get(OAuthMetadata.approvalPath, query: [OAuthApprovalEndpoint.handleParameter: handle]))
        note("the redirect to the page of a request asked with nobody waiting",
             fixture.get(OAuthMetadata.authorizePath, query: OAuthTestServer.authorizeParameters()))

        // The terminal and serve's lines to it are where the codes go; they hold no handle and no cookie.
        var toTheOwner = shown.values.map { ("a line the terminal shows", $0) }
        for reply in opener.replies.values {
            toTheOwner.append(("a line serve sent on the socket", String(decoding: try JSONEncoder().encode(reply), as: UTF8.self)))
        }
        var outputs = answers
        outputs += fixture.approvals.log.lines.map { ("a log line", $0) }
        let logFiles = files(under: PermissionPolicy.globalConfigDir)
        outputs += logFiles + files(under: fixture.directory) + files(under: socketDirectory)

        XCTAssertTrue(logFiles.contains { $0.source == "the file debug.log" && $0.text.contains("198.51.100.9") },
                      "the log file was among the outputs searched: \(logFiles.map(\.source))")
        XCTAssertTrue(shown.values.joined().contains("Example App"))
        XCTAssertTrue(opener.replies.values.contains(.approved(clientName: "Example App", nameIsVerified: false,
                                                               returnsTo: "app.example.com",
                                                               address: OAuthTestServer.peer.host)))
        XCTAssertTrue(answers.contains { $0.source == "the page after a wrong code" && $0.text.hasPrefix("400 ") })
        XCTAssertGreaterThanOrEqual(fixture.approvals.log.lines.count, 4)

        for (source, text) in outputs {
            for secret in [Self.approvedCode, Self.waitingCode, Self.wrongCode] {
                XCTAssertEqual(leaks(of: secret, in: text), [], "\(source) holds an approval code: \(text.prefix(300))")
            }
        }
        // A handle opens its page, so it is in the redirect that names the page and nowhere else.
        for (source, text) in outputs + toTheOwner
        where !source.hasPrefix("the redirect to the ") || source.hasSuffix("application") {
            for secret in [handle, other] {
                XCTAssertEqual(SecretSearch.leaks(of: secret, in: text), [], "\(source) holds a handle")
            }
        }
        // The cookie that names the browser goes back to that browser, in the answer that stores its request, and nowhere else.
        XCTAssertTrue(answers[0].text.contains(ApprovalDeskHarness.browser), "the redirect sets the cookie")
        for (source, text) in outputs + toTheOwner
        where !source.hasPrefix("the redirect to the ") || source.hasSuffix("application") {
            XCTAssertEqual(SecretSearch.leaks(of: ApprovalDeskHarness.browser, in: text), [],
                           "\(source) holds the browser's cookie")
        }
    }
}
