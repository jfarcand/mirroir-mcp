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
// ABOUTME: Tests for the record of this Mac's certificate keys: an ordered key is on disk before the certificate request
// ABOUTME: leaves, a key that cannot be recorded stops the order, and the file is private and free of duplicates.

import CryptoKit
import XCTest
@testable import mirroir_mcp

final class CertificateKeyLedgerTests: XCTestCase {

    private typealias Script = ScriptedACMETransport

    private var directory = ""
    private let hostname = "k7q2m4xw3nbv5hty.relay.example"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: directory)
    }

    private struct UnusedResponder: ACMEChallengeServing {
        func serve(certificate: [UInt8], key: P256.Signing.PrivateKey) throws -> UInt16 { 0 }
        func stop() {}
    }

    /// An authority whose authorization is already valid and whose order is ready, so the next step is
    /// finalize. `atFinalize` sees the finalize request's body; finalize then fails, ending the order.
    private func readyForFinalize(atFinalize: @escaping @Sendable (Data?) -> Void) -> Script {
        let order = "{\"status\":\"ready\",\"authorizations\":[\"\(Script.base)/authz/1\"],"
            + "\"finalize\":\"\(Script.base)/finalize/1\"}"
        let authorization = "{\"status\":\"valid\",\"identifier\":{\"type\":\"dns\",\"value\":\"\(hostname)\"},"
            + "\"challenges\":[]}"
        return Script { url, body, _ in
            switch url {
            case Script.base + "/dir": return Script.response(200, Script.directory())
            case Script.base + "/nonce": return Script.response(204, headers: ["Replay-Nonce": "n"])
            case Script.base + "/acct":
                return Script.response(201, Data("{}".utf8), headers: ["Location": Script.base + "/acct/1",
                                                                       "Replay-Nonce": "n"])
            case Script.base + "/order":
                return Script.response(201, Data(order.utf8), headers: ["Location": Script.base + "/order/1",
                                                                         "Replay-Nonce": "n"])
            case Script.base + "/order/1": return Script.response(200, Data(order.utf8), headers: ["Replay-Nonce": "n"])
            case Script.base + "/authz/1":
                return Script.response(200, Data(authorization.utf8), headers: ["Replay-Nonce": "n"])
            case Script.base + "/finalize/1":
                atFinalize(body)
                return Script.problem("serverInternal", status: 500, nonce: "n")
            default: return Script.response(404)
            }
        }
    }

    private func manager(_ transport: Script, stateDirectory: String) throws -> ACMECertificateManager {
        try ACMECertificateManager(
            hostname: hostname, options: .init(directoryURL: Script.base + "/dir", contact: nil, caFile: nil),
            certificatePath: directory + "/tls/fullchain.pem", keyPath: directory + "/tls/privkey.pem",
            stateDirectory: stateDirectory, accountKeys: SoftwareAccountKeys(), transport: transport,
            responder: UnusedResponder(), log: { _ in }, sleep: { _ in })
    }

    /// The SPKI digest of the key a finalize body's CSR names.
    private func csrKeyDigest(_ body: Data?) throws -> String {
        let jws = try XCTUnwrap(try JSONSerialization.jsonObject(with: try XCTUnwrap(body)) as? [String: String])
        let payload = try XCTUnwrap(ACMEJWS.decodeBase64url(try XCTUnwrap(jws["payload"])))
        let request = try XCTUnwrap(try JSONSerialization.jsonObject(with: payload) as? [String: String])
        let csr = try XCTUnwrap(ACMEJWS.decodeBase64url(try XCTUnwrap(request["csr"])))
        // A P-256 SubjectPublicKeyInfo: SEQUENCE(89) { algorithm, BIT STRING(66) }, 91 bytes in all.
        let header: [UInt8] = [0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]
        let bytes = Array(csr)
        let start = try XCTUnwrap((0...(bytes.count - header.count)).first { Array(bytes[$0..<($0 + header.count)]) == header })
        let spki = Data(bytes[start..<(start + 91)])
        return SHA256.hash(data: spki).map { String(format: "%02x", $0) }.joined()
    }

    func testTheOrderedKeyIsOnDiskBeforeTheCertificateRequestLeaves() throws {
        let acmeDirectory = directory + "/acme"
        let seen = SeenAtFinalize()
        let transport = readyForFinalize { body in
            seen.set(body: body, recorded: (try? CertificateKeyLedger.keys(for: "k7q2m4xw3nbv5hty.relay.example",
                                                                           in: acmeDirectory)) ?? [])
        }
        let manager = try manager(transport, stateDirectory: acmeDirectory)
        manager.tunnelChanged(up: true)
        manager.stop()
        guard case .failed = manager.pass() else { return XCTFail("the scripted finalize fails") }
        let atFinalize = try XCTUnwrap(seen.value)
        let digest = try csrKeyDigest(atFinalize.body)
        XCTAssertEqual(atFinalize.recorded, [digest], "the key the CSR names was recorded before finalize")
        XCTAssertEqual(try CertificateKeyLedger.keys(for: hostname, in: acmeDirectory), [digest],
                       "and stays recorded after the order failed")
        let entry = try XCTUnwrap(try CertificateKeyLedger.load(from: acmeDirectory).keys.first)
        XCTAssertEqual(entry.source, .ordered)
        let attributes = try FileManager.default.attributesOfItem(atPath: CertificateKeyLedger.path(in: acmeDirectory))
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testAKeyThatCannotBeRecordedStopsTheOrderBeforeFinalize() throws {
        let acmeDirectory = directory + "/acme"
        try FileManager.default.createDirectory(atPath: acmeDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // A record that cannot be read is never overwritten: the order stops instead.
        try Data("not json".utf8).write(to: URL(fileURLWithPath: CertificateKeyLedger.path(in: acmeDirectory)))
        chmod(CertificateKeyLedger.path(in: acmeDirectory), 0o600)
        let seen = SeenAtFinalize()
        let transport = readyForFinalize { seen.set(body: $0, recorded: []) }
        let manager = try manager(transport, stateDirectory: acmeDirectory)
        manager.tunnelChanged(up: true)
        manager.stop()
        guard case .failed(let reason, _) = manager.pass() else { return XCTFail("the order goes on") }
        XCTAssertNil(seen.value, "no certificate request was sent")
        XCTAssertTrue(reason.contains("key record"), reason)
    }

    func testRecordingTwiceKeepsOneEntryPerHostname() throws {
        let digest = String(repeating: "a", count: 64)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(try CertificateKeyLedger.record(digest, hostname: hostname, source: .ordered, at: date,
                                                      in: directory))
        XCTAssertFalse(try CertificateKeyLedger.record(digest, hostname: hostname.uppercased(), source: .installed,
                                                       at: date, in: directory))
        XCTAssertTrue(try CertificateKeyLedger.record(digest, hostname: "other.relay.example", source: .ordered,
                                                      at: date, in: directory))
        XCTAssertEqual(try CertificateKeyLedger.load(from: directory).keys.count, 2)
        XCTAssertEqual(try CertificateKeyLedger.keys(for: "other.relay.example", in: directory), [digest])
    }

    func testOnlyAnInstalledCertificateForTheHostnameIsRecorded() throws {
        let path = directory + "/fullchain.pem"
        XCTAssertFalse(try CertificateKeyLedger.recordInstalled(certificatePath: path, hostname: hostname,
                                                                at: Date(), in: directory), "no file")
        try CertSpotterFixtures.leafPEM().write(toFile: path, atomically: true, encoding: .utf8)
        XCTAssertFalse(try CertificateKeyLedger.recordInstalled(certificatePath: path, hostname: hostname,
                                                                at: Date(), in: directory), "another name")
        XCTAssertTrue(try CertificateKeyLedger.recordInstalled(certificatePath: path,
                                                               hostname: CertificateWatchPolicyTests.hostname,
                                                               at: Date(), in: directory))
    }

    /// What the scripted authority saw at finalize.
    private final class SeenAtFinalize: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: (body: Data?, recorded: Set<String>)?
        var value: (body: Data?, recorded: Set<String>)? { lock.withLock { seen } }
        func set(body: Data?, recorded: Set<String>) { lock.withLock { seen = (body, recorded) } }
    }
}
