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
// ABOUTME: What the pairing tests share: the client fixtures' loader, a clock that steps, a scripted exchange and a search for leaked secrets.
// ABOUTME: The exchange is a mock, in tests only: no server can be asked for a 30-digit Retry-After on demand, and the real client has its own tests.

import Foundation
import XCTest
@testable import mirroir_mcp

/// Loads the pairing vectors of `Tests/Fixtures/relay-pairing`: three files copied unchanged
/// from the relay's specification at commit `b22d580` (its pairing vectors for a connector).
/// A fixture is never edited to fit: where a case and the connector disagree, the connector is wrong.
enum RelayPairingFixtures {

    struct LoadError: Error, CustomStringConvertible {
        let description: String
    }

    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/relay-pairing")

    /// The members of `pairing.json` that a test reads. `description` and
    /// `test_only_warning` are prose.
    enum Member: String, CaseIterable {
        case publicKey = "public_key_x963_hex"
        case devicePublicKeyParam = "device_public_key_param"
        case thumbprint = "jwk_thumbprint_sha256_hex"
        case fingerprint
        case deviceName = "device_name"
        case deviceAuthorizationBody = "device_authorization_request_body"
        case deviceCode = "device_code"
        case userCode = "user_code_display"
        case tokenBody = "token_request_body"
        case enrolmentToken = "enrolment_token"
        case rateLimitedBody = "rate_limited_response_body"
        case unavailableBody = "temporarily_unavailable_response_body"
    }

    static let prose: Set<String> = ["description", "test_only_warning"]

    static func pairingObject() throws -> [String: String] {
        let data = try Data(contentsOf: root.appendingPathComponent("pairing.json"))
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: String] else {
            throw LoadError(description: "pairing.json is not a flat object of text")
        }
        return object
    }

    static func pairing(_ member: Member) throws -> String {
        guard let value = try pairingObject()[member.rawValue] else {
            throw LoadError(description: "pairing.json has no \(member.rawValue)")
        }
        return value
    }

    /// The test key of the fixtures, public half only.
    static func publicKey() throws -> [UInt8] {
        guard let bytes = RelayFixtures.bytes(hex: try pairing(.publicKey)) else {
            throw LoadError(description: "public_key_x963_hex is not lowercase hexadecimal")
        }
        return bytes
    }

    /// One answer with 429 or 503, and the wait a connector gives it.
    struct RefusedCase {
        let name: String
        let status: Int
        let retryAfter: String?
        let body: String
        let interval: Int
        let wait: Int

        var reply: RelayPairingExchangeResult {
            .reply(.init(status: status, retryAfter: retryAfter, body: Data(body.utf8), reusedConnection: false))
        }
    }

    static func refusedCases() throws -> [RefusedCase] {
        let data = try Data(contentsOf: root.appendingPathComponent("refused-requests.json"))
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cases = object["cases"] as? [[String: Any]] else {
            throw LoadError(description: "refused-requests.json has no cases")
        }
        return try cases.map { item in
            guard let name = item["name"] as? String, let status = item["status"] as? Int,
                  let body = item["body"] as? String, let interval = item["interval_secs"] as? Int,
                  let wait = item["wait_secs"] as? Int, item.keys.contains("retry_after") else {
                throw LoadError(description: "a case of refused-requests.json lacks a member: \(item["name"] ?? "?")")
            }
            return RefusedCase(name: name, status: status, retryAfter: item["retry_after"] as? String, body: body,
                               interval: interval, wait: wait)
        }
    }
}

/// A device key that announces the fixtures' public key and cannot sign: a pairing never signs.
struct PublicOnlyDeviceKey: RelayDeviceKey {
    let publicKey: [UInt8]
    func signature(for bytes: [UInt8]) throws -> [UInt8] { throw CocoaError(.featureUnsupported) }
    var isInSecureEnclave: Bool { true }
}

/// A clock that moves forward by each wait it is asked for, and runs the work at once.
/// A fake, because a pairing waits minutes and decides by the time that passed.
final class SteppingScheduler: RelayScheduling, @unchecked Sendable {
    // @unchecked Sendable: every property is guarded by `lock`.
    private struct Entry: RelayScheduled {
        func cancel() {}
    }

    private let lock = NSLock()
    private var time: TimeInterval = 20_000
    private var waited: [TimeInterval] = []

    func now() -> TimeInterval { lock.withLock { time } }

    /// The delay of every one-shot so far, in order.
    var delays: [TimeInterval] { lock.withLock { waited } }

    func advance(_ seconds: TimeInterval) { lock.withLock { time += seconds } }

    func schedule(after delay: TimeInterval, _ work: @escaping @Sendable () -> Void) -> any RelayScheduled {
        lock.withLock {
            waited.append(delay)
            time += delay
        }
        work()
        return Entry()
    }

    func repeating(every interval: TimeInterval, _ work: @escaping @Sendable () -> Void) -> any RelayScheduled {
        Entry()
    }
}

/// Answers pairing requests from a list, and records each request with the clock's reading.
final class ScriptedPairingExchange: RelayPairingExchanging, @unchecked Sendable {
    // @unchecked Sendable: every property is guarded by `lock`.
    struct Post: Equatable {
        let path: RelayPairingPath
        let form: Data
        let at: TimeInterval
    }

    private let lock = NSLock()
    private let scheduler: SteppingScheduler
    private var answers: [RelayPairingExchangeResult]
    private var recorded: [Post] = []
    private var closes = 0
    /// Called with the number of each request, from 0, before it is answered.
    var onPost: (@Sendable (Int) -> Void)?

    init(_ scheduler: SteppingScheduler, _ answers: [RelayPairingExchangeResult]) {
        self.scheduler = scheduler
        self.answers = answers
    }

    var posts: [Post] { lock.withLock { recorded } }
    var closeCount: Int { lock.withLock { closes } }
    var unusedAnswers: Int { lock.withLock { answers.count } }

    func post(_ path: RelayPairingPath, form: Data) -> RelayPairingExchangeResult {
        onPost?(lock.withLock { recorded.count })
        return lock.withLock {
            XCTAssertEqual(closes, 0, "a request was sent after the exchange was closed")
            recorded.append(Post(path: path, form: form, at: scheduler.now()))
            guard !answers.isEmpty else {
                XCTFail("the pairing sent a request the test has no answer for")
                return .failed("the script is over")
            }
            return answers.removeFirst()
        }
    }

    func close() { lock.withLock { closes += 1 } }
}

/// The bodies and answers a test relay gives. The fixtures hold no 200 body, so these are
/// written here from the members the fixtures do hold.
enum PairingAnswers {

    static let verificationURI = "https://\(TestRelay.hostname)/pair"
    static let pending = reply(400, body: #"{"error":"authorization_pending"}"#)
    static let slowDown = reply(400, body: #"{"error":"slow_down"}"#)

    static func reply(_ status: Int, retryAfter: String? = nil, body: String = "",
                      reused: Bool = false) -> RelayPairingExchangeResult {
        .reply(.init(status: status, retryAfter: retryAfter, body: Data(body.utf8), reusedConnection: reused))
    }

    static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func grantBody(deviceCode: String, userCode: String, uri: String = verificationURI,
                          expiresIn: Int = 600, interval: Int? = 5) -> String {
        var object: [String: Any] = ["device_code": deviceCode, "user_code": userCode, "verification_uri": uri,
                                     "expires_in": expiresIn]
        if let interval { object["interval"] = interval }
        return json(object)
    }

    static func approvalBody(token: String, expiresIn: Int = 600, host: String = TestRelay.hostname,
                             provider: String = "github", name: String = "octocat") -> String {
        json(["enrolment_token": token, "expires_in": expiresIn, "relay_hostname": host,
              "account": ["id": "5f0c1e", "provider": provider, "name": name]])
    }

    /// The 200 that starts the fixtures' pairing.
    static func fixtureGrant(interval: Int? = 5, expiresIn: Int = 600) throws -> RelayPairingExchangeResult {
        reply(200, body: grantBody(deviceCode: try RelayPairingFixtures.pairing(.deviceCode),
                                   userCode: try RelayPairingFixtures.pairing(.userCode),
                                   expiresIn: expiresIn, interval: interval))
    }

    /// The 200 that ends the fixtures' pairing.
    static func fixtureApproval(name: String = "octocat", host: String = TestRelay.hostname,
                                expiresIn: Int = 600) throws -> RelayPairingExchangeResult {
        reply(200, body: approvalBody(token: try RelayPairingFixtures.pairing(.enrolmentToken), expiresIn: expiresIn,
                                      host: host, name: name))
    }

    /// The grant of the fixtures' pairing, parsed.
    static func grant(interval: Int? = 5, expiresIn: Int = 600) throws -> RelayPairingGrant {
        let body = grantBody(deviceCode: try RelayPairingFixtures.pairing(.deviceCode),
                             userCode: try RelayPairingFixtures.pairing(.userCode),
                             expiresIn: expiresIn, interval: interval)
        return try RelayPairingResponse.grant(body: Data(body.utf8), dialledHost: TestRelay.hostname).get()
    }
}

/// Collects what a pairing shows and logs.
final class PairingTranscript: @unchecked Sendable {
    // @unchecked Sendable: every property is guarded by `lock`.
    private let lock = NSLock()
    private var shownLines: [String] = []
    private var loggedLines: [String] = []
    private var verboseLines: [String] = []

    var shown: [String] { lock.withLock { shownLines } }
    /// Every log line, the verbose ones among them.
    var logged: [String] { lock.withLock { loggedLines } }
    var verbose: [String] { lock.withLock { verboseLines } }

    func show(_ text: String) { lock.withLock { shownLines.append(text) } }

    /// Records a pairing event as the text the command line prints for it.
    func progress(_ event: RelayPairingProgress) { show(event.cliText) }

    func log(_ line: String, verbose: Bool) {
        lock.withLock {
            loggedLines.append(line)
            if verbose { verboseLines.append(line) }
        }
    }
}

/// Finds a secret in text however it was written out: as it is, as a run of decimal
/// bytes (a printed array, or a dump with one byte a line), in hexadecimal or in base64.
enum SecretSearch {

    static let formNames = ["text", "decimal bytes", "hexadecimal", "base64"]

    /// The names of the forms of `secret` that `output` holds.
    static func leaks(of secret: String, in output: String) -> [String] {
        let bytes = Array(secret.utf8)
        var found: [String] = []
        if output.contains(secret) { found.append(formNames[0]) }
        if holdsDecimalRun(of: bytes, in: output) { found.append(formNames[1]) }
        if output.lowercased().contains(bytes.map { String(format: "%02x", $0) }.joined()) { found.append(formNames[2]) }
        if output.contains(Data(bytes).base64EncodedString()) { found.append(formNames[3]) }
        return found
    }

    /// Whether the numbers written in `output`, in order, hold `bytes` as one run.
    private static func holdsDecimalRun(of bytes: [UInt8], in output: String) -> Bool {
        let numbers = output.split(whereSeparator: { !$0.isASCII || !$0.isNumber }).map { Int($0) ?? -1 }
        let wanted = bytes.map(Int.init)
        guard !wanted.isEmpty, numbers.count >= wanted.count else { return false }
        return (0...(numbers.count - wanted.count)).contains { Array(numbers[$0..<($0 + wanted.count)]) == wanted }
    }
}
