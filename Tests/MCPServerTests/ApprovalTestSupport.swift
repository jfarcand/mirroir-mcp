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
// ABOUTME: What the approval tests share: a desk on a clock and bytes the test sets, a request to open, and a socket directory.
// ABOUTME: The desk, the socket and the prompt under test are the production ones; only time and randomness are scripted.

import Foundation
import XCTest
@testable import HelperLib
@testable import mirroir_mcp

/// A monotonic clock the tests move by hand.
final class ApprovalTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: TimeInterval = 1_000

    var now: TimeInterval { lock.withLock { current } }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { current += seconds }
    }
}

/// Stands in for the system's random bytes, so a test knows each code
/// before it is drawn. Codes come from `codes` while it has any, then from
/// a count of the codes drawn; handles always come from a counter, so no two are equal.
final class ApprovalTestBytes: @unchecked Sendable {
    private let lock = NSLock()
    private var scripted: [String] = []
    private var drawn = 0
    private var handles: UInt64 = 0

    /// Draw these codes next, in order.
    func script(_ codes: [String]) {
        lock.withLock { scripted += codes }
    }

    func bytes(_ count: Int) -> [UInt8] {
        lock.withLock {
            if count == TimingConstants.oauthApprovalCodeLength {
                if !scripted.isEmpty {
                    return scripted.removeFirst().compactMap { letter in
                        ApprovalCode.alphabet.firstIndex(of: letter).map(UInt8.init)
                    }
                }
                // The count of codes drawn, in base 20 and offset per position,
                // so no two drawn codes are equal.
                drawn += 1
                var rest = drawn
                return (0..<count).map { position in
                    let digit = rest % ApprovalCode.alphabet.count
                    rest /= ApprovalCode.alphabet.count
                    return UInt8((digit + position + 1) % ApprovalCode.alphabet.count)
                }
            }
            handles += 1
            return withUnsafeBytes(of: handles.bigEndian) { Array($0) }
                + [UInt8](repeating: 0x5A, count: count - MemoryLayout<UInt64>.size)
        }
    }
}

/// Collects the lines a desk records.
final class ApprovalTestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    private var writer: (@Sendable (String) -> Void)?

    var lines: [String] { lock.withLock { stored } }

    /// Pass each line to `writer` too: the production log writer, when a test reads the log file.
    func alsoWrite(_ writer: @escaping @Sendable (String) -> Void) {
        lock.withLock { self.writer = writer }
    }

    func append(_ line: String) {
        let writer = lock.withLock { () -> (@Sendable (String) -> Void)? in
            stored.append(line)
            return self.writer
        }
        writer?(line)
    }
}

/// One production desk with its clock, bytes and log in the test's hands.
final class ApprovalDeskHarness {
    static let peer = PeerAddress(host: "203.0.113.7")
    /// The cookie value of the browser the helpers below open and read requests with.
    static let browser = String(repeating: "b", count: ApprovalCookie.valueLength)

    let clock = ApprovalTestClock()
    let bytes = ApprovalTestBytes()
    let log = ApprovalTestLog()
    let desk: ApprovalDesk

    init() {
        desk = ApprovalDesk(now: { [clock] in clock.now }, randomBytes: { [bytes] in bytes.bytes($0) },
                            log: { [log] in log.append($0) })
    }

    /// A request that passed every check of the authorize endpoint.
    static func request(clientID: String = "https://app.example.com/client.json", name: String = "Example App",
                        redirect: String = "https://app.example.com/callback") throws -> OAuthAuthorizeEndpoint.Approved {
        let client = OAuthClient(clientID: clientID, name: name, registration: .dynamic, authMethod: .none,
                                 secretHash: nil, grantTypes: [.authorizationCode, .refreshToken],
                                 redirectURIs: [redirect], createdAt: Date(timeIntervalSince1970: 1_900_000_000))
        let resource = ProtectedResource(
            identifier: try XCTUnwrap(ResourceIdentifier("https://phone.example.com/mcp")), scope: "mcp")
        return OAuthAuthorizeEndpoint.Approved(
            client: client, verified: true, redirectURI: redirect, state: "st4te", scope: ["mcp"],
            resource: resource, codeChallenge: PKCE.challenge(for: String(repeating: "v3r1f13r-", count: 6)))
    }

    /// Begin a wait, as a connection of `auth approve` does.
    func enter(file: StaticString = #filePath, line: UInt = #line) throws -> ApprovalDesk.WaiterID {
        guard case .waiting(let waiter) = desk.owner.enter() else {
            XCTFail("the desk was busy", file: file, line: line)
            throw CocoaError(.featureUnsupported)
        }
        return waiter
    }

    /// Open `request` from `host`, in `browser`, and return its handle.
    func open(_ request: OAuthAuthorizeEndpoint.Approved? = nil, from host: String = peer.host,
              browser: String = browser, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let opened = desk.browser.open(try request ?? Self.request(), peer: PeerAddress(host: host),
                                       browser: browser)
        guard case .opened(let handle) = opened else {
            XCTFail("the request was not opened: \(opened)", file: file, line: line)
            throw CocoaError(.featureUnsupported)
        }
        let code = try newestCode(file: file, line: line)
        codesLock.withLock { codes[handle] = code }
        return handle
    }

    private let codesLock = NSLock()
    private var codes: [String: String] = [:]

    /// The code `auth approve` shows for the request `open` returned `handle` for, as shown.
    func code(of handle: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        try XCTUnwrap(codesLock.withLock { codes[handle] }, "no request was opened with this handle",
                      file: file, line: line)
    }

    /// The code `auth approve` shows for the request stored last, as shown.
    func newestCode(file: StaticString = #filePath, line: UInt = #line) throws -> String {
        try XCTUnwrap(desk.owner.pending().last?.code, "no request waits", file: file, line: line)
    }

    /// How many wrong codes the page of `handle` may still send; nil when it does not wait.
    func triesLeft(_ handle: String) -> Int? {
        guard case .pending(_, let left) = desk.browser.outcome(handle: handle) else { return nil }
        return left
    }
}

/// The desk's browser side as the one browser of most tests uses it. A test
/// about which browser may read a request names the browsers itself.
extension ApprovalDesk.BrowserSide {

    func open(_ request: OAuthAuthorizeEndpoint.Approved, peer: PeerAddress) -> ApprovalDesk.Opened {
        open(request, peer: peer, browser: ApprovalDeskHarness.browser)
    }

    func outcome(handle: String) -> ApprovalDesk.Outcome {
        outcome(handle: handle, browser: ApprovalDeskHarness.browser)
    }

    func submit(handle: String, typed: String) -> ApprovalDesk.Submitted {
        submit(handle: handle, browser: ApprovalDeskHarness.browser, typed: typed)
    }
}

/// Stands in for the wait's timer, so no test waits ten real minutes.
final class ApprovalManualTimer: @unchecked Sendable {
    private let lock = NSLock()
    private var work: [@Sendable () -> Void] = []
    private(set) var delays: [TimeInterval] = []

    func schedule(_ delay: TimeInterval, _ fire: @escaping @Sendable () -> Void) {
        lock.withLock {
            delays.append(delay)
            work.append(fire)
        }
    }

    func fire() {
        let pending = lock.withLock { () -> [@Sendable () -> Void] in
            defer { work = [] }
            return work
        }
        pending.forEach { $0() }
    }

    var scheduled: Int { lock.withLock { work.count } }
}

/// A private directory with a path short enough for a Unix socket: the
/// system's limit is 103 bytes, and the temporary directory takes half of it.
enum ApprovalSocketDirectory {

    static func make() throws -> String {
        let name = "ap-" + UUID().uuidString.prefix(8).lowercased()
        let directory = NSTemporaryDirectory() + name
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return directory
    }
}

/// The owner at the Mac, as `mirroir-mcp auth approve` is: a connection to
/// the real approval socket that has begun its wait.
final class ApprovalSocketOwner {
    private let channel: any ApprovalChannel

    init(path: String, file: StaticString = #filePath, line: UInt = #line) throws {
        channel = try ApprovalSocketClient(path: path).open()
        try channel.send(.wait)
        XCTAssertEqual(try channel.receive(), .waiting(seconds: TimingConstants.oauthApprovalWaitSeconds),
                       file: file, line: line)
    }

    /// The next list serve pushes that holds a request: what the terminal shows.
    func nextList() throws -> [ApprovalSummary] {
        while let reply = try channel.receive() {
            if case .pending(let list) = reply, !list.isEmpty { return list }
        }
        throw CocoaError(.fileReadUnknown)
    }

    /// Serve's next reply that is not a list: how the wait ended.
    func end() throws -> ApprovalReply? {
        while let reply = try channel.receive() {
            if case .pending = reply { continue }
            return reply
        }
        return nil
    }

    /// Type `no`, and return serve's answer to it.
    func refuse() throws -> ApprovalReply? {
        try channel.send(.refuseAll)
        return try end()
    }

    func close() {
        channel.close()
    }
}

/// What a request's page sends and shows.
enum ApprovalPageText {

    /// Whether `html` asks for a code: the page of a waiting request.
    static func asksForACode(_ html: String) -> Bool {
        html.contains("<form method=\"post\">") && html.contains("name=\"\(OAuthPages.codeField)\"")
    }

    /// Whether `html` is the page that loads its own address again to go on.
    static func continues(_ html: String) -> Bool {
        html.contains("<meta http-equiv=\"refresh\" content=\"0\">")
    }

    /// The POST a request's page sends with `typed`, from the tests' browser on this server's origin.
    static func submission(handle: String, typed: String, origin: String? = OAuthTestServer.issuer,
                           headers: [String: String] = [:]) -> HTTPRequest {
        var all = OAuthTestServer.browserCookie
        all["content-type"] = OAuthHTTP.formMediaType
        all["origin"] = origin
        all.merge(headers) { _, given in given }
        return HTTPRequest(method: "POST", path: OAuthMetadata.approvalPath,
                           query: OAuthTestServer.form([OAuthApprovalEndpoint.handleParameter: handle]),
                           headers: all, body: Data(OAuthTestServer.form([OAuthPages.codeField: typed]).utf8))
    }
}

/// The whole approval of one request, in one process: someone waits on the
/// Mac, the browser asks, the owner reads the request's code in the list and
/// types it on the page (or types no on the Mac), and the page's next load
/// collects the answer.
enum ApprovalFlow {

    /// - Parameters:
    ///   - query: The authorization request.
    ///   - desk: The harness of the desk `respond`'s server opens requests on.
    ///   - refusing: The owner types `no` when true.
    ///   - respond: The authorization server under test.
    /// - Returns: The collected answer; or the authorize endpoint's own, when
    ///   the request fails a check and is never stored.
    static func run(query: [String: String], desk: ApprovalDeskHarness, refusing: Bool = false,
                    file: StaticString = #filePath, line: UInt = #line,
                    respond: (HTTPRequest) -> HTTPResponse) -> HTTPResponse {
        let owner = desk.desk.owner
        guard case .waiting(let waiter) = owner.enter() else {
            XCTFail("another wait is in progress", file: file, line: line)
            return .text(500, "the test's desk was busy")
        }
        defer { owner.leave(waiter) }
        let asked = respond(HTTPRequest(method: "GET", path: OAuthMetadata.authorizePath,
                                        query: OAuthTestServer.form(query),
                                        headers: OAuthTestServer.browserCookie, body: Data()))
        guard let handle = OAuthTestServer.handle(in: asked) else { return asked }
        let pending = HTTPRequest(method: "GET", path: OAuthMetadata.approvalPath,
                                  query: OAuthTestServer.form([OAuthApprovalEndpoint.handleParameter: handle]),
                                  headers: OAuthTestServer.browserCookie, body: Data())
        guard ApprovalPageText.asksForACode(String(decoding: respond(pending).body, as: UTF8.self)) else {
            XCTFail("the pending page asks for no code", file: file, line: line)
            return asked
        }
        if refusing {
            _ = owner.refuseAll(as: waiter)
        } else {
            guard let code = owner.pending().last?.code else {
                XCTFail("the Mac lists no request", file: file, line: line)
                return asked
            }
            let sent = respond(ApprovalPageText.submission(handle: handle, typed: code))
            XCTAssertEqual(sent.status, 200, file: file, line: line)
            XCTAssertTrue(ApprovalPageText.continues(String(decoding: sent.body, as: UTF8.self)),
                          "the code was not taken", file: file, line: line)
        }
        return respond(pending)
    }
}
