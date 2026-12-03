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
// ABOUTME: Tests for turning PEM files into an in-memory TLS identity: the key forms accepted, the keys refused,
// ABOUTME: the chain order, and the key file's privacy rules. Fixtures come from /usr/bin/openssl at test time.

import Security
import XCTest
@testable import mirroir_mcp

final class TLSIdentityLoaderTests: XCTestCase {

    private var certificates: TLSTestCertificates?

    override func setUpWithError() throws {
        let made = try TLSTestCertificates()
        certificates = made
        try made.makeChain()
    }

    override func tearDown() {
        certificates?.remove()
        certificates = nil
    }

    private func fixtures() throws -> TLSTestCertificates { try XCTUnwrap(certificates) }

    private func subject(_ certificate: SecCertificate) -> String? {
        SecCertificateCopySubjectSummary(certificate) as String?
    }

    private func refusal(certificate: String, key: String) throws -> TLSIdentityLoader.LoadError? {
        do {
            _ = try TLSIdentityLoader.identity(certificatePEM: certificate, keyPEM: key)
            return nil
        } catch let error as TLSIdentityLoader.LoadError {
            return error
        }
    }

    func testAPKCS8KeyAndItsChainLoadInFileOrder() throws {
        let files = try fixtures()
        let identity = try TLSIdentityLoader.load(certificatePath: files.path("fullchain.pem"),
                                                  keyPath: files.path("leaf.key"))
        XCTAssertEqual(subject(identity.leaf), "localhost")
        XCTAssertEqual(identity.intermediates.map(subject), ["mirroir test intermediate"])
    }

    func testASEC1KeyLoads() throws {
        let files = try fixtures()
        let identity = try TLSIdentityLoader.identity(certificatePEM: files.text("fullchain.pem"),
                                                      keyPEM: files.text("leaf.sec1"))
        XCTAssertEqual(subject(identity.leaf), "localhost")
    }

    func testAP384KeyLoads() throws {
        let files = try fixtures()
        try files.ecKey("p384.key", curve: "secp384r1")
        try files.selfSigned("p384.pem", key: "p384.key")
        let identity = try TLSIdentityLoader.identity(certificatePEM: files.text("p384.pem"),
                                                      keyPEM: files.text("p384.key"))
        XCTAssertTrue(identity.intermediates.isEmpty)
    }

    func testRSAKeysAreRefusedWithTheFix() throws {
        let files = try fixtures()
        try files.rsaKey("rsa.key")
        for name in ["rsa.key", "rsa.key.pk8"] {
            XCTAssertEqual(try refusal(certificate: files.text("fullchain.pem"), key: files.text(name)),
                           .unsupportedKey, name)
        }
        XCTAssertTrue(TLSIdentityLoader.LoadError.unsupportedKey.errorDescription?.contains("--key-type ecdsa") == true)
    }

    func testAKeyOfAnotherCertificateIsRefused() throws {
        let files = try fixtures()
        XCTAssertEqual(try refusal(certificate: files.text("fullchain.pem"), key: files.text("int.key")),
                       .keyDoesNotMatchCertificate)
    }

    func testACertificateWithExplicitCurveParametersIsRefusedNotCrashed() throws {
        let files = try fixtures()
        try files.explicitParameters("explicit.pem")
        XCTAssertEqual(try refusal(certificate: files.text("explicit.pem"), key: files.text("leaf.key")),
                       .certificateKeyUnreadable)
    }

    func testAFileWithoutACertificateIsRefused() throws {
        let files = try fixtures()
        XCTAssertEqual(try refusal(certificate: "", key: files.text("leaf.key")), .noCertificate)
        XCTAssertEqual(try refusal(certificate: files.text("leaf.key"), key: files.text("leaf.key")), .noCertificate)
    }

    func testAMalformedCertificateBlockNamesItsPlace() throws {
        let files = try fixtures()
        let broken = try files.text("leaf.pem")
            + "\(TLSIdentityLoader.certificateBegin)\nbm90IGEgY2VydGlmaWNhdGU=\n\(TLSIdentityLoader.certificateEnd)\n"
        XCTAssertEqual(try refusal(certificate: broken, key: files.text("leaf.key")), .malformedCertificate(index: 1))
    }

    func testAKeyFileOthersCanReadIsRefused() throws {
        let files = try fixtures()
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: files.path("leaf.key"))
        XCTAssertThrowsError(try TLSIdentityLoader.load(certificatePath: files.path("fullchain.pem"),
                                                        keyPath: files.path("leaf.key"))) {
            XCTAssertEqual($0 as? PrivateFile.LoadError, .permissionsTooOpen(files.path("leaf.key"), mode: 0o644))
        }
    }

    func testAMissingCertificateFileIsNamed() throws {
        let files = try fixtures()
        let missing = files.path("absent.pem")
        XCTAssertThrowsError(try TLSIdentityLoader.load(certificatePath: missing, keyPath: files.path("leaf.key"))) {
            XCTAssertEqual($0 as? TLSIdentityLoader.LoadError, .unreadableCertificate(missing))
        }
    }
}
