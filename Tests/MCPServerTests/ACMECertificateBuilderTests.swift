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
// ABOUTME: Tests for the hand-written DER: encoder primitives against known encodings, and the CSR and challenge
// ABOUTME: certificate decoded back by /usr/bin/openssl and Security.framework, with their signatures checked by CryptoKit.

import CryptoKit
import Security
import XCTest
@testable import mirroir_mcp

final class ACMECertificateBuilderTests: XCTestCase {

    private let hostname = "k7q2m4xw3nbv5hty.relay.example"

    // MARK: - Encoder primitives

    func testLengthsUseTheShortAndLongForms() {
        XCTAssertEqual(ACMEDER.length(0), [0x00])
        XCTAssertEqual(ACMEDER.length(127), [0x7F])
        XCTAssertEqual(ACMEDER.length(128), [0x81, 0x80])
        XCTAssertEqual(ACMEDER.length(256), [0x82, 0x01, 0x00])
    }

    func testIntegersAreMinimalAndPositive() {
        XCTAssertEqual(ACMEDER.integer(0), [0x02, 0x01, 0x00])
        XCTAssertEqual(ACMEDER.integer(2), [0x02, 0x01, 0x02])
        XCTAssertEqual(ACMEDER.integer(128), [0x02, 0x02, 0x00, 0x80])
        XCTAssertEqual(ACMEDER.unsignedInteger([0x00, 0x00, 0x7F]), [0x02, 0x01, 0x7F])
        XCTAssertEqual(ACMEDER.unsignedInteger([0xFF]), [0x02, 0x02, 0x00, 0xFF])
    }

    func testObjectIdentifiersMatchTheirKnownEncodings() {
        // ecdsa-with-SHA256 and id-pe-acmeIdentifier, as openssl encodes them.
        XCTAssertEqual(ACMEDER.objectIdentifier(ACMECertificateBuilder.ecdsaWithSHA256),
                       [0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02])
        XCTAssertEqual(ACMEDER.objectIdentifier(ACMECertificateBuilder.acmeIdentifier),
                       [0x06, 0x08, 0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x01, 0x1F])
    }

    func testTimesAreUTCTimeThenGeneralizedTime() {
        XCTAssertEqual(ACMEDER.time(Date(timeIntervalSince1970: 0)), [0x17, 0x0D] + Array("700101000000Z".utf8))
        let in2050 = Date(timeIntervalSince1970: 2_524_608_000)
        XCTAssertEqual(ACMEDER.time(in2050), [0x18, 0x0F] + Array("20500101000000Z".utf8))
    }

    func testSetMembersAreSorted() {
        XCTAssertEqual(ACMEDER.set([[0x05, 0x00], [0x01, 0x01, 0x00]]), [0x31, 0x05, 0x01, 0x01, 0x00, 0x05, 0x00])
    }

    // MARK: - Decoded back

    private func openssl(_ arguments: [String], input: [UInt8]) throws -> String {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("object.der")
        try Data(input).write(to: file)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: TLSTestCertificates.openssl)
        process.arguments = arguments + ["-in", file.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 0, text)
        return text
    }

    /// The body, the algorithm and the signature of a signed DER object.
    private func signedParts(_ der: [UInt8]) throws -> (body: [UInt8], signature: [UInt8]) {
        var outer = ACMECertificateID.DERReader(der)
        var parts = ACMECertificateID.DERReader(try XCTUnwrap(outer.read(tag: ACMEDER.sequenceTag)))
        let body = ACMEDER.tlv(ACMEDER.sequenceTag, try XCTUnwrap(parts.read(tag: ACMEDER.sequenceTag)))
        XCTAssertEqual(parts.read(tag: ACMEDER.sequenceTag), ACMEDER.objectIdentifier(ACMECertificateBuilder.ecdsaWithSHA256))
        let bits = try XCTUnwrap(parts.read(tag: ACMEDER.bitStringTag))
        XCTAssertEqual(bits.first, 0, "no unused bits")
        return (body, Array(bits.dropFirst()))
    }

    func testTheCSRVerifiesInOpenSSLAndNamesTheHost() throws {
        let key = P256.Signing.PrivateKey()
        let csr = try ACMECertificateBuilder.certificateRequest(hostname: hostname, key: key)
        let text = try openssl(["req", "-inform", "DER", "-noout", "-text", "-verify"], input: csr)
        XCTAssertTrue(text.contains("verify OK"), text)
        XCTAssertTrue(text.contains("CN=\(hostname)") || text.contains("CN = \(hostname)"), text)
        XCTAssertTrue(text.contains("DNS:\(hostname)"), text)
        XCTAssertTrue(text.contains("ecdsa-with-SHA256"), text)
        let parts = try signedParts(csr)
        let signature = try P256.Signing.ECDSASignature(derRepresentation: parts.signature)
        XCTAssertTrue(key.publicKey.isValidSignature(signature, for: Data(parts.body)))
    }

    func testAHostnameTooLongForACommonNameIsInTheSANOnly() throws {
        let long = String(repeating: "a", count: 60) + ".relay.example"
        let csr = try ACMECertificateBuilder.certificateRequest(hostname: long, key: P256.Signing.PrivateKey())
        let text = try openssl(["req", "-inform", "DER", "-noout", "-text", "-verify"], input: csr)
        XCTAssertTrue(text.contains("verify OK"), text)
        XCTAssertTrue(text.contains("DNS:\(long)"), text)
        XCTAssertFalse(text.contains("CN"), text)
    }

    func testTheChallengeCertificateCarriesTheCriticalAcmeIdentifier() throws {
        let key = P256.Signing.PrivateKey()
        let digest = ACMEJWS.acmeIdentifierDigest(keyAuthorization: "token.thumbprint")
        let now = Date()
        let certificate = try ACMECertificateBuilder.challengeCertificate(
            hostname: hostname, keyAuthorizationDigest: digest, key: key, now: now)
        let text = try openssl(["x509", "-inform", "DER", "-noout", "-text"], input: certificate)
        XCTAssertTrue(text.contains("Version: 3"), text)
        XCTAssertTrue(text.contains("DNS:\(hostname)"), text)
        XCTAssertTrue(text.contains("1.3.6.1.5.5.7.1.31: critical"), text)
        // The extension's value is the DER OCTET STRING holding the 32-byte digest.
        let structure = try openssl(["asn1parse", "-inform", "DER"], input: certificate)
        let digestHex = digest.map { String(format: "%02X", $0) }.joined()
        XCTAssertTrue(structure.contains("[HEX DUMP]:0420" + digestHex), structure)

        // Security.framework reads it and finds the key it was signed with.
        let parsed = try XCTUnwrap(SecCertificateCreateWithData(nil, Data(certificate) as CFData))
        let publicKey = try XCTUnwrap(SecCertificateCopyKey(parsed))
        XCTAssertEqual(SecKeyCopyExternalRepresentation(publicKey, nil) as Data?, key.publicKey.x963Representation)
        XCTAssertTrue(TLSListener.covers(parsed, host: hostname))
        let notAfter = try XCTUnwrap(TLSListener.notAfter(parsed))
        XCTAssertEqual(notAfter.timeIntervalSince(now), ACMECertificateBuilder.challengeLifetime, accuracy: 1)
        let parts = try signedParts(certificate)
        let signature = try P256.Signing.ECDSASignature(derRepresentation: parts.signature)
        XCTAssertTrue(key.publicKey.isValidSignature(signature, for: Data(parts.body)))
    }

    func testTheChallengeCertificateAndKeyMakeAServableIdentity() throws {
        let key = P256.Signing.PrivateKey()
        let certificate = try ACMECertificateBuilder.challengeCertificate(
            hostname: hostname, keyAuthorizationDigest: [UInt8](repeating: 7, count: 32), key: key)
        let identity = try TLSIdentityLoader.identity(
            certificatePEM: ACMECertificateBuilder.pem(certificate, label: "CERTIFICATE"), keyPEM: key.pemRepresentation)
        XCTAssertTrue(identity.intermediates.isEmpty)
        XCTAssertNil(ACMECertificateID.of(certificate), "a self-signed certificate has no authority key identifier")
    }

    func testTheARIIdentifierOfAnIssuedCertificate() throws {
        // A leaf signed by a CA with a subject key identifier carries it as its authority key identifier.
        let files = try TLSTestCertificates()
        defer { files.remove() }
        try files.ecKey("ca.key")
        try files.run(["req", "-x509", "-new", "-sha256", "-key", "ca.key", "-out", "ca.pem", "-days", "2",
                       "-subj", "/CN=ari test CA", "-addext", "basicConstraints=critical,CA:TRUE",
                       "-addext", "subjectKeyIdentifier=hash"])
        try files.ecKey("leaf.key")
        try files.run(["req", "-new", "-key", "leaf.key", "-out", "leaf.csr", "-subj", "/CN=\(hostname)"])
        try files.write("leaf.ext", "subjectAltName=DNS:\(hostname)\nauthorityKeyIdentifier=keyid\n")
        try files.run(["x509", "-req", "-sha256", "-in", "leaf.csr", "-CA", "ca.pem", "-CAkey", "ca.key",
                       "-set_serial", "3", "-out", "leaf.pem", "-days", "2", "-extfile", "leaf.ext"])
        let leaf = try XCTUnwrap(try TLSIdentityLoader.parseCertificates(try files.text("leaf.pem")).first)
        let der = Array(SecCertificateCopyData(leaf) as Data)
        let parts = try XCTUnwrap(ACMECertificateID.parts(of: der))
        XCTAssertEqual(parts.serial, [0x03])
        XCTAssertEqual(parts.keyIdentifier.count, 20)
        XCTAssertEqual(ACMECertificateID.of(der), ACMEJWS.base64url(parts.keyIdentifier) + ".Aw")
        XCTAssertNil(ACMECertificateID.of(Array(der.prefix(40))))
        XCTAssertNil(ACMECertificateID.of([]))
    }
}
