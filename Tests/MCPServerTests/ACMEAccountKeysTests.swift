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
// ABOUTME: The ACME account key in the Secure Enclave: made once per directory, read back, and the PEM key of an
// ABOUTME: earlier version removed only after the directory accepted the new account. Files go to a temporary directory.

import CryptoKit
import Foundation
import XCTest
@testable import mirroir_mcp

final class ACMEAccountKeysTests: XCTestCase {

    private var directory = ""
    private let url = URL(string: ScriptedACMETransport.base + "/dir")

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("acme-keys-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: directory)
    }

    private func mode(_ path: String) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        return (try XCTUnwrap(attributes[.posixPermissions] as? NSNumber)).intValue & 0o777
    }

    /// A PEM account key where an earlier version kept it.
    private func writeLegacyKey(for directoryURL: URL) throws -> String {
        let path = ACMEStore.accountDirectory(for: directoryURL, in: directory) + "/" + ACMEStore.legacyAccountKeyFileName
        try ACMEStore.write(Data(P256.Signing.PrivateKey().pemRepresentation.utf8), to: path)
        return path
    }

    // MARK: - The key

    func testTheAccountKeyIsMadeInTheSecureEnclaveOnceAndReadBack() throws {
        let keys = ACMEAccountKeys(directory: directory)
        let url = try XCTUnwrap(url)
        guard SecureEnclave.isAvailable else {
            XCTAssertThrowsError(try keys.accountKey(for: url)) {
                XCTAssertEqual($0 as? SecureEnclaveKey.KeyError, .unavailableForCertificates)
            }
            return
        }
        let first = try keys.accountKey(for: url)
        XCTAssertTrue(first is SecureEnclave.P256.Signing.PrivateKey)
        let path = keys.path(for: url)
        XCTAssertEqual(try mode(path), 0o600)
        let blob = try XCTUnwrap(Data(base64Encoded: try PrivateFile.load(path: path, minimumLength: 1)))
        XCTAssertGreaterThan(blob.count, 32, "a Secure Enclave blob, not a private scalar")
        XCTAssertEqual(try keys.accountKey(for: url).publicKey.x963Representation, first.publicKey.x963Representation,
                       "the same key is read back, not replaced")
        let other = try keys.accountKey(for: try XCTUnwrap(URL(string: "https://other.test/dir")))
        XCTAssertNotEqual(other.publicKey.x963Representation, first.publicKey.x963Representation,
                          "another directory gets another account")
    }

    func testAMacWithoutASecureEnclaveIsToldAtStartWhyNoCertificateIsObtained() throws {
        let keys = ACMEAccountKeys(directory: directory, enclaveAvailable: false)
        XCTAssertThrowsError(try manager(ScriptedACMETransport { _, _, _ in throw ACMEError.transport("unused") },
                                         accountKeys: keys)) {
            XCTAssertEqual($0.localizedDescription, "Obtaining the certificate by ACME needs a Mac with Apple silicon "
                           + "or a T2 chip, the same Macs iPhone Mirroring needs.")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: keys.path(for: try XCTUnwrap(url))), "nothing is written")
    }

    func testAnAccountKeyFileOthersCanReadIsRefused() throws {
        let keys = ACMEAccountKeys(directory: directory)
        let url = try XCTUnwrap(url)
        let path = keys.path(for: url)
        try ACMEStore.write(Data("AAAA\n".utf8), to: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        XCTAssertThrowsError(try keys.accountKey(for: url)) { XCTAssertTrue($0 is ACMEError) }
    }

    // MARK: - The PEM key of an earlier version

    func testTheEarlierPEMKeyIsRemovedOnlyForTheDirectoryWhoseAccountWorks() throws {
        let keys = ACMEAccountKeys(directory: directory)
        let url = try XCTUnwrap(url)
        let legacy = try writeLegacyKey(for: url)
        let otherLegacy = try writeLegacyKey(for: try XCTUnwrap(URL(string: "https://other.test/dir")))
        keys.accountWorks(for: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy))
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherLegacy), "another directory's account is untouched")
        keys.accountWorks(for: url)
    }

    /// An authority that answers the directory, a nonce and the new account, then fails the order.
    private func acceptsTheAccountOnly() -> ScriptedACMETransport {
        ScriptedACMETransport { url, _, _ in
            switch url {
            case ScriptedACMETransport.base + "/dir": return ScriptedACMETransport.response(200, ScriptedACMETransport.directory())
            case ScriptedACMETransport.base + "/nonce":
                return ScriptedACMETransport.response(204, headers: ["Replay-Nonce": "n"])
            case ScriptedACMETransport.base + "/acct":
                return ScriptedACMETransport.response(201, Data("{}".utf8), headers: [
                    "Location": ScriptedACMETransport.base + "/acct/1", "Replay-Nonce": "n"])
            default: return ScriptedACMETransport.problem("serverInternal", status: 500, nonce: "n")
            }
        }
    }

    private struct UnusedResponder: ACMEChallengeServing {
        func serve(certificate: [UInt8], key: P256.Signing.PrivateKey) throws -> UInt16 { 0 }
        func stop() {}
    }

    private func manager(_ transport: ScriptedACMETransport,
                         accountKeys: (any ACMEAccountKeyStoring)?) throws -> ACMECertificateManager {
        let manager = try ACMECertificateManager(
            hostname: "k7q2m4xw3nbv5hty.relay.example",
            options: .init(directoryURL: ScriptedACMETransport.base + "/dir", contact: nil, caFile: nil),
            certificatePath: directory + "/tls/fullchain.pem", keyPath: directory + "/tls/privkey.pem",
            stateDirectory: directory, accountKeys: accountKeys, transport: transport,
            responder: UnusedResponder(), log: { _ in }, sleep: { _ in })
        manager.tunnelChanged(up: true)
        manager.stop()
        return manager
    }

    func testAnAccountTheDirectoryNeverAcceptedRemovesNothing() throws {
        let keys = SoftwareAccountKeys()
        let unreachable = ScriptedACMETransport { _, _, _ in throw ACMEError.transport("scripted: connection refused") }
        guard case .failed = try manager(unreachable, accountKeys: keys).pass() else { return XCTFail("no failure") }
        XCTAssertTrue(keys.confirmedDirectories.isEmpty)
    }

    func testAnAccountTheDirectoryAcceptedIsConfirmedEvenWhenTheOrderFails() throws {
        let keys = SoftwareAccountKeys()
        guard case .failed = try manager(acceptsTheAccountOnly(), accountKeys: keys).pass() else {
            return XCTFail("no failure")
        }
        XCTAssertEqual(keys.confirmedDirectories, [try XCTUnwrap(url)])
    }

    /// The whole migration on a Mac with a Secure Enclave: a new key, a new account, then the PEM file goes.
    func testAnEarlierPEMKeyIsReplacedByASecureEnclaveAccount() throws {
        let url = try XCTUnwrap(url)
        let legacy = try writeLegacyKey(for: url)
        guard SecureEnclave.isAvailable else {
            XCTAssertThrowsError(try manager(acceptsTheAccountOnly(), accountKeys: nil))
            XCTAssertTrue(FileManager.default.fileExists(atPath: legacy), "nothing is removed without a new account")
            return
        }
        let transport = acceptsTheAccountOnly()
        _ = try manager(transport, accountKeys: nil).pass()
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy))
        XCTAssertTrue(FileManager.default.fileExists(atPath: ACMEAccountKeys(directory: directory).path(for: url)))
        // The new account was registered with the Secure Enclave key, by its JWK.
        let accountRequest = try XCTUnwrap(transport.requests.first { $0.url == ScriptedACMETransport.base + "/acct" })
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: try XCTUnwrap(accountRequest.body))
            as? [String: String])
        let header = try XCTUnwrap(ACMEJWS.decodeBase64url(try XCTUnwrap(object["protected"])))
        let key = try ACMEAccountKeys(directory: directory).accountKey(for: url)
        XCTAssertTrue(String(decoding: header, as: UTF8.self).contains(ACMEJWS.jwk(key.publicKey)))
    }
}
