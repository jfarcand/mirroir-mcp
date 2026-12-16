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
// ABOUTME: Tests for the certificate manager's decisions: no order while the tunnel is down, a back-off after a failure
// ABOUTME: that survives a restart, a valid certificate left alone until renewal, and the files and modes ACME writes.

import CryptoKit
import XCTest
@testable import mirroir_mcp

final class ACMECertificateManagerTests: XCTestCase {

    private var directory = ""

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("acme-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: directory)
    }

    /// A responder that is never reached: these tests stop before any challenge.
    private struct UnusedResponder: ACMEChallengeServing {
        func serve(certificate: [UInt8], key: P256.Signing.PrivateKey) throws -> UInt16 { 0 }
        func stop() {}
    }

    private let options = ACMECertificateManager.Options(directoryURL: ScriptedACMETransport.base + "/dir",
                                                         contact: nil, caFile: nil)

    private func manager(_ transport: ScriptedACMETransport, host: String = "k7q2m4xw3nbv5hty.relay.example",
                         now: Date = Date()) throws -> ACMECertificateManager {
        try ACMECertificateManager(
            hostname: host, options: options, certificatePath: directory + "/tls/fullchain.pem",
            keyPath: directory + "/tls/privkey.pem", stateDirectory: directory + "/acme", transport: transport,
            responder: UnusedResponder(), now: { now }, log: { _ in }, sleep: { _ in })
    }

    /// An authority that never answers.
    private func unreachable() -> ScriptedACMETransport {
        ScriptedACMETransport { _, _, _ in throw ACMEError.transport("scripted: connection refused") }
    }

    func testNothingIsOrderedWhileTheTunnelIsDown() throws {
        let transport = unreachable()
        let outcome = try manager(transport).pass()
        guard case .waiting(_, let reason) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(reason, "tunnel down")
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testAFailureBacksOffAndTheBackOffSurvivesARestart() throws {
        // Whole seconds, as the state file keeps them.
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let transport = unreachable()
        let first = try manager(transport, now: now)
        first.tunnelChanged(up: true)
        first.stop()
        guard case .failed(let reason, let retry) = first.pass() else { return XCTFail("no failure") }
        XCTAssertTrue(reason.contains("connection refused"))
        XCTAssertEqual(retry, now + ACMEAttemptPolicy.firstBackoff)
        let sent = transport.requests.count
        XCTAssertGreaterThan(sent, 0)

        // A pass right after, and a new serve reading the same state, both wait: nothing is sent.
        guard case .waiting(let until, "back-off") = first.pass() else { return XCTFail("no back-off") }
        XCTAssertEqual(until, retry)
        let restarted = try manager(transport, now: now + 60)
        restarted.tunnelChanged(up: true)
        restarted.stop()
        guard case .waiting = restarted.pass() else { return XCTFail("the restart ordered again") }
        XCTAssertEqual(transport.requests.count, sent)

        let state = try XCTUnwrap(ACMEState.load(from: directory + "/acme"))
        XCTAssertEqual(state.attempts.map(\.outcome), [.failed])
        XCTAssertNotNil(state.lastError)
        XCTAssertEqual(state.nextAttempt, retry)
    }

    func testAnOrderCutShortByAKillIsOnDiskAndHoldsTheNextOne() throws {
        // Whole seconds, as the state file keeps them.
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        // What a serve killed between sending the order and its answer leaves behind.
        var state = ACMEState(directory: options.directoryURL, hostname: "k7q2m4xw3nbv5hty.relay.example")
        state.attempts = [.init(at: now - 60, hostname: state.hostname, directory: options.directoryURL,
                                outcome: .started)]
        try state.save(to: directory + "/acme")
        let transport = unreachable()
        let restarted = try manager(transport, now: now)
        restarted.tunnelChanged(up: true)
        guard case .waiting(let until, "back-off") = restarted.pass() else { return XCTFail("the restart ordered") }
        XCTAssertEqual(until, now - 60 + ACMEAttemptPolicy.firstBackoff)
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testTheAttemptIsRecordedBeforeTheOrderGoesOut() throws {
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let stateDirectory = directory + "/acme"
        let seen = SeenOnDisk()
        // The authority's first answer reads the state file: the attempt must already be there.
        let transport = ScriptedACMETransport { _, _, _ in
            seen.set(ACMEState.load(from: stateDirectory)?.attempts.map(\.outcome))
            throw ACMEError.transport("scripted: connection refused")
        }
        let manager = try manager(transport, now: now)
        manager.tunnelChanged(up: true)
        _ = manager.pass()
        XCTAssertEqual(seen.outcomes, [.started])
        XCTAssertEqual(ACMEState.load(from: stateDirectory)?.attempts.map(\.outcome), [.failed], "settled, not added")
    }

    /// What the scripted authority saw in the state file, across its queue.
    private final class SeenOnDisk: @unchecked Sendable {
        // @unchecked Sendable: `value` is guarded by `lock`.
        private let lock = NSLock()
        private var value: [ACMEAttemptPolicy.Attempt.Outcome]?
        func set(_ outcomes: [ACMEAttemptPolicy.Attempt.Outcome]?) {
            lock.withLock { if value == nil { value = outcomes } }
        }
        var outcomes: [ACMEAttemptPolicy.Attempt.Outcome]? { lock.withLock { value } }
    }

    func testAValidCertificateIsLeftAloneUntilTwoThirdsOfItsLife() throws {
        let files = try TLSTestCertificates()
        defer { files.remove() }
        try files.makeChain()
        try ACMEStore.installCertificate(chainPEM: try files.text("fullchain.pem"), keyPEM: try files.text("leaf.key"),
                                         certificatePath: directory + "/tls/fullchain.pem",
                                         keyPath: directory + "/tls/privkey.pem")
        let transport = ScriptedACMETransport { _, _, _ in
            ScriptedACMETransport.response(200, ScriptedACMETransport.directory())
        }
        let manager = try manager(transport, host: "localhost")
        manager.tunnelChanged(up: true)
        manager.stop()
        guard case .serving(let renewal) = manager.pass() else { return XCTFail("not serving") }
        let identity = try TLSIdentityLoader.load(certificatePath: directory + "/tls/fullchain.pem",
                                                  keyPath: directory + "/tls/privkey.pem")
        let notBefore = try XCTUnwrap(TLSListener.notBefore(identity.leaf))
        let notAfter = try XCTUnwrap(TLSListener.notAfter(identity.leaf))
        XCTAssertEqual(renewal.timeIntervalSince(notBefore), notAfter.timeIntervalSince(notBefore) * 2 / 3, accuracy: 1)
        XCTAssertTrue(transport.requests.allSatisfy { $0.body == nil }, "no order went out")
    }

    func testTheAccountKeyAndTheCertificateFilesAreReadableByTheUserAlone() throws {
        _ = try manager(unreachable())
        let url = try XCTUnwrap(URL(string: options.directoryURL))
        let keyPath = ACMEStore.accountDirectory(for: url, in: directory + "/acme") + "/" + ACMEStore.accountKeyFileName
        XCTAssertEqual(try mode(keyPath), 0o600)
        // The same key is read back, not replaced.
        let first = try ACMEStore.accountKey(for: url, in: directory + "/acme")
        let second = try ACMEStore.accountKey(for: url, in: directory + "/acme")
        XCTAssertEqual(first.rawRepresentation, second.rawRepresentation)
        // Another directory gets another account.
        let other = try ACMEStore.accountKey(for: try XCTUnwrap(URL(string: "https://other.test/dir")),
                                             in: directory + "/acme")
        XCTAssertNotEqual(other.rawRepresentation, first.rawRepresentation)

        try ACMEStore.installCertificate(chainPEM: "chain", keyPEM: "key", certificatePath: directory + "/tls/c.pem",
                                         keyPath: directory + "/tls/k.pem")
        XCTAssertEqual(try mode(directory + "/tls/c.pem"), 0o600)
        XCTAssertEqual(try mode(directory + "/tls/k.pem"), 0o600)
        XCTAssertEqual(try mode(directory + "/tls"), 0o700)
    }

    func testAnAccountKeyOthersCanReadIsRefused() throws {
        let url = try XCTUnwrap(URL(string: options.directoryURL))
        _ = try ACMEStore.accountKey(for: url, in: directory + "/acme")
        let keyPath = ACMEStore.accountDirectory(for: url, in: directory + "/acme") + "/" + ACMEStore.accountKeyFileName
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: keyPath)
        XCTAssertThrowsError(try ACMEStore.accountKey(for: url, in: directory + "/acme"))
    }

    func testAnHTTPDirectoryIsRefused() {
        XCTAssertThrowsError(try ACMECertificateManager(
            hostname: "a.example", options: .init(directoryURL: "http://acme.test/dir", contact: nil, caFile: nil),
            certificatePath: directory + "/c", keyPath: directory + "/k", stateDirectory: directory,
            transport: unreachable(), responder: UnusedResponder()))
    }

    private func mode(_ path: String) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        return (try XCTUnwrap(attributes[.posixPermissions] as? NSNumber)).intValue & 0o777
    }
}
