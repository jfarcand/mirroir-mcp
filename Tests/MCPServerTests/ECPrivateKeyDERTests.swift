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
// ABOUTME: Tests for reading an EC key's scalar from SEC1 and PKCS#8 DER, a short (unpadded) scalar included,
// ABOUTME: and for refusing what is not a P-256 or P-384 key. Keys are made in-process; one chain comes from openssl.

import CryptoKit
import Foundation
import XCTest
@testable import mirroir_mcp

final class ECPrivateKeyDERTests: XCTestCase {

    private static let p256OID: [UInt8] = [0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]
    private static let p384OID: [UInt8] = [0x06, 0x05, 0x2B, 0x81, 0x04, 0x00, 0x22]
    private static let ecPublicKeyOID: [UInt8] = [0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]
    private static let rsaEncryptionOID: [UInt8] = [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]

    // MARK: - DER and PEM builders

    private static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        if content.count < 0x80 { return [tag, UInt8(content.count)] + content }
        if content.count <= 0xFF { return [tag, 0x81, UInt8(content.count)] + content }
        return [tag, 0x82, UInt8(content.count >> 8), UInt8(content.count & 0xFF)] + content
    }

    /// A SEC1 key holding `scalar` as written (no padding added), naming `curveOID` unless nil.
    private static func sec1(_ scalar: [UInt8], curveOID: [UInt8]?) -> [UInt8] {
        var fields = tlv(0x02, [1]) + tlv(0x04, scalar)
        if let curveOID { fields += tlv(0xA0, curveOID) }
        return tlv(0x30, fields)
    }

    private static func pkcs8(_ inner: [UInt8], algorithmOID: [UInt8] = ecPublicKeyOID, curveOID: [UInt8]) -> [UInt8] {
        tlv(0x30, tlv(0x02, [0]) + tlv(0x30, algorithmOID + curveOID) + tlv(0x04, inner))
    }

    private static func pem(_ label: String, _ der: [UInt8]) -> String {
        "-----BEGIN \(label)-----\n\(Data(der).base64EncodedString(options: .lineLength64Characters))\n"
            + "-----END \(label)-----\n"
    }

    /// A P-256 key whose scalar starts with a zero byte, the case LibreSSL writes one byte short.
    private static func p256KeyWithLeadingZero() -> P256.Signing.PrivateKey {
        while true {
            let key = P256.Signing.PrivateKey()
            if key.rawRepresentation.first == 0 { return key }
        }
    }

    private static func p384KeyWithLeadingZero() -> P384.Signing.PrivateKey {
        while true {
            let key = P384.Signing.PrivateKey()
            if key.rawRepresentation.first == 0 { return key }
        }
    }

    // MARK: - Tests

    func testAShortP256ScalarInSEC1IsPaddedAndLoads() throws {
        let key = Self.p256KeyWithLeadingZero()
        let short = Array(key.rawRepresentation.dropFirst())
        let pem = Self.pem(ECPrivateKeyDER.sec1Label, Self.sec1(short, curveOID: Self.p256OID))

        XCTAssertEqual(ECPrivateKeyDER.scalar(pem: pem), .init(curve: .p256, bytes: key.rawRepresentation))
        XCTAssertEqual(try TLSIdentityLoader.privateKey(pem).publicX963, key.publicKey.x963Representation)
    }

    func testAShortP256ScalarInPKCS8IsPaddedAndLoads() throws {
        let key = Self.p256KeyWithLeadingZero()
        let inner = Self.sec1(Array(key.rawRepresentation.dropFirst()), curveOID: nil)
        let pem = Self.pem(ECPrivateKeyDER.pkcs8Label, Self.pkcs8(inner, curveOID: Self.p256OID))

        XCTAssertEqual(try TLSIdentityLoader.privateKey(pem).privateX963, key.x963Representation)
    }

    func testAShortP384ScalarLoads() throws {
        let key = Self.p384KeyWithLeadingZero()
        let short = Array(key.rawRepresentation.dropFirst())
        let pem = Self.pem(ECPrivateKeyDER.sec1Label, Self.sec1(short, curveOID: Self.p384OID))

        XCTAssertEqual(try TLSIdentityLoader.privateKey(pem).publicX963, key.publicKey.x963Representation)
    }

    func testAFullLengthKeyWrittenByCryptoKitReadsBack() throws {
        let key = P256.Signing.PrivateKey()
        XCTAssertEqual(ECPrivateKeyDER.scalar(pem: key.pemRepresentation), .init(curve: .p256, bytes: key.rawRepresentation))
        let p384 = P384.Signing.PrivateKey()
        XCTAssertEqual(try TLSIdentityLoader.privateKey(p384.pemRepresentation).publicX963,
                       p384.publicKey.x963Representation)
    }

    func testAnECParametersBlockBeforeTheKeyIsSkipped() throws {
        let key = P256.Signing.PrivateKey()
        let pem = Self.pem("EC PARAMETERS", Self.p256OID)
            + Self.pem(ECPrivateKeyDER.sec1Label, Self.sec1(Array(key.rawRepresentation), curveOID: Self.p256OID))
        XCTAssertEqual(try TLSIdentityLoader.privateKey(pem).publicX963, key.publicKey.x963Representation)
    }

    func testWhatIsNotAP256OrP384KeyIsRefused() {
        let scalar = [UInt8](repeating: 7, count: 32)
        let refused: [(String, String)] = [
            ("RSA in PKCS#8", Self.pem(ECPrivateKeyDER.pkcs8Label,
                                       Self.pkcs8(Self.tlv(0x30, []), algorithmOID: Self.rsaEncryptionOID,
                                                  curveOID: Self.tlv(0x05, [])))),
            ("PKCS#1 RSA label", Self.pem("RSA PRIVATE KEY", Self.tlv(0x30, Self.tlv(0x02, [0])))),
            ("encrypted", Self.pem("ENCRYPTED PRIVATE KEY", Self.tlv(0x30, []))),
            ("unknown curve", Self.pem(ECPrivateKeyDER.sec1Label,
                                       Self.sec1(scalar, curveOID: [0x06, 0x05, 0x2B, 0x81, 0x04, 0x00, 0x23]))),
            ("no curve at all", Self.pem(ECPrivateKeyDER.sec1Label, Self.sec1(scalar, curveOID: nil))),
            ("scalar too long", Self.pem(ECPrivateKeyDER.sec1Label, Self.sec1(scalar + [1], curveOID: Self.p256OID))),
            ("curves disagree", Self.pem(ECPrivateKeyDER.pkcs8Label,
                                         Self.pkcs8(Self.sec1(scalar, curveOID: Self.p384OID), curveOID: Self.p256OID))),
            ("SEC1 version 2", Self.pem(ECPrivateKeyDER.sec1Label,
                                        Self.tlv(0x30, Self.tlv(0x02, [2]) + Self.tlv(0x04, scalar)))),
            ("not PEM", "hello"),
        ]
        for (name, pem) in refused {
            XCTAssertNil(ECPrivateKeyDER.scalar(pem: pem), name)
            XCTAssertThrowsError(try TLSIdentityLoader.privateKey(pem), name) {
                XCTAssertEqual($0 as? TLSIdentityLoader.LoadError, .unsupportedKey, name)
            }
        }
    }

    func testTruncatedOrTrailingDERIsRefused() {
        let whole = Self.sec1([UInt8](repeating: 7, count: 32), curveOID: Self.p256OID)
        XCTAssertNil(ECPrivateKeyDER.sec1(Data(whole.dropLast()), curve: nil))
        XCTAssertNil(ECPrivateKeyDER.sec1(Data(whole + [0]), curve: nil))
        XCTAssertNil(ECPrivateKeyDER.element(at: 0, in: [0x30, 0x83, 0, 0, 1, 0]), "three length bytes")
        XCTAssertNil(ECPrivateKeyDER.element(at: 0, in: [0x30, 0x80]), "indefinite length")
    }

    /// The case seen in the field: openssl signs a certificate for a key whose
    /// scalar is one byte short, and the identity is built from both.
    func testAnIdentityLoadsForACertificateWhoseKeyIsShort() throws {
        let files = try TLSTestCertificates()
        defer { files.remove() }
        let key = Self.p256KeyWithLeadingZero()
        let short = Array(key.rawRepresentation.dropFirst())
        try files.write("short.key", Self.pem(ECPrivateKeyDER.sec1Label, Self.sec1(short, curveOID: Self.p256OID)))
        try files.selfSigned("short.pem", key: "short.key")

        let identity = try TLSIdentityLoader.identity(certificatePEM: files.text("short.pem"),
                                                      keyPEM: files.text("short.key"))
        XCTAssertTrue(identity.intermediates.isEmpty)
    }
}
