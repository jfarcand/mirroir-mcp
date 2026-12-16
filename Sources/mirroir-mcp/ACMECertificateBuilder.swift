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
// ABOUTME: Builds the two signed DER objects ACME needs from a P-256 key: the CSR sent at finalize (RFC 2986)
// ABOUTME: and the self-signed TLS-ALPN-01 challenge certificate with its critical acmeIdentifier extension (RFC 8737).

import CryptoKit
import Foundation

/// The CSR and the challenge certificate, as hand-written DER signed with ECDSA P-256 SHA-256.
enum ACMECertificateBuilder {

    /// ecdsa-with-SHA256 (RFC 5758 section 3.2): its parameters are absent, not NULL.
    static let ecdsaWithSHA256: [UInt64] = [1, 2, 840, 10045, 4, 3, 2]
    /// id-at-commonName.
    static let commonName: [UInt64] = [2, 5, 4, 3]
    /// id-ce-subjectAltName.
    static let subjectAltName: [UInt64] = [2, 5, 29, 17]
    /// id-pe-acmeIdentifier (RFC 8737 section 6.1).
    static let acmeIdentifier: [UInt64] = [1, 3, 6, 1, 5, 5, 7, 1, 31]
    /// pkcs-9-at-extensionRequest (RFC 2985).
    static let extensionRequest: [UInt64] = [1, 2, 840, 113549, 1, 9, 14]
    /// The longest commonName X.520 allows (ub-common-name); a longer name goes in the SAN alone.
    static let maxCommonNameLength = 64
    /// The `[2] dNSName` choice of GeneralName.
    private static let dnsNameTag: UInt8 = 2
    /// X.509 v3, encoded as 2.
    private static let version3: UInt64 = 2
    /// Bytes of a certificate serial number: 16 random bytes, under the 20 RFC 5280 allows.
    private static let serialLength = 16
    /// How far back a challenge certificate's validity starts, for a validator whose clock runs behind.
    static let challengeBackdate: TimeInterval = 3_600
    /// How long a challenge certificate is valid: it is served only while one authorization is pending.
    static let challengeLifetime: TimeInterval = 7 * 24 * 3_600

    /// A PKCS#10 request for `hostname`, signed with `key`. The name is in the
    /// subjectAltName (what ACME reads) and, when it fits, the commonName.
    static func certificateRequest(hostname: String, key: P256.Signing.PrivateKey) throws -> [UInt8] {
        let attributes = ACMEDER.sequence([
            ACMEDER.objectIdentifier(extensionRequest),
            ACMEDER.set([ACMEDER.sequence([subjectAltNameExtension(hostname)])]),
        ])
        let info = ACMEDER.sequence([
            ACMEDER.integer(0),
            name(hostname),
            Array(key.publicKey.derRepresentation),
            ACMEDER.implicitConstructed(0, attributes),
        ])
        return try signed(info, with: key)
    }

    /// The TLS-ALPN-01 certificate for `hostname`: self-signed, valid around
    /// `now`, one dNSName, and the critical acmeIdentifier extension holding
    /// the SHA-256 digest of the key authorization.
    static func challengeCertificate(hostname: String, keyAuthorizationDigest: [UInt8],
                                     key: P256.Signing.PrivateKey, now: Date = Date()) throws -> [UInt8] {
        let algorithm = ACMEDER.sequence([ACMEDER.objectIdentifier(ecdsaWithSHA256)])
        let identifierValue = ACMEDER.octetString(keyAuthorizationDigest)
        let extensions = ACMEDER.sequence([
            subjectAltNameExtension(hostname),
            ACMEDER.sequence([
                ACMEDER.objectIdentifier(acmeIdentifier),
                ACMEDER.boolean(true),
                ACMEDER.octetString(identifierValue),
            ]),
        ])
        let tbs = ACMEDER.sequence([
            ACMEDER.explicit(0, ACMEDER.integer(version3)),
            ACMEDER.unsignedInteger(randomSerial()),
            algorithm,
            name(hostname),
            ACMEDER.sequence([ACMEDER.time(now - challengeBackdate), ACMEDER.time(now + challengeLifetime)]),
            name(hostname),
            Array(key.publicKey.derRepresentation),
            ACMEDER.explicit(3, extensions),
        ])
        return try signed(tbs, with: key)
    }

    /// `SEQUENCE { body, algorithm, BIT STRING signature }`: the shape of a CSR and of a certificate.
    private static func signed(_ body: [UInt8], with key: P256.Signing.PrivateKey) throws -> [UInt8] {
        let signature = try key.signature(for: Data(body))
        return ACMEDER.sequence([
            body,
            ACMEDER.sequence([ACMEDER.objectIdentifier(ecdsaWithSHA256)]),
            ACMEDER.bitString(Array(signature.derRepresentation)),
        ])
    }

    /// The subjectAltName extension naming `hostname` only, not critical.
    private static func subjectAltNameExtension(_ hostname: String) -> [UInt8] {
        let names = ACMEDER.sequence([ACMEDER.implicitPrimitive(dnsNameTag, Array(hostname.utf8))])
        return ACMEDER.sequence([ACMEDER.objectIdentifier(subjectAltName), ACMEDER.octetString(names)])
    }

    /// `CN=<hostname>`, or the empty name when the hostname is too long for a commonName.
    private static func name(_ hostname: String) -> [UInt8] {
        guard hostname.count <= maxCommonNameLength else { return ACMEDER.sequence([]) }
        let attribute = ACMEDER.sequence([ACMEDER.objectIdentifier(commonName), ACMEDER.utf8String(hostname)])
        return ACMEDER.sequence([ACMEDER.set([attribute])])
    }

    private static func randomSerial() -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: serialLength)
        for index in bytes.indices { bytes[index] = UInt8.random(in: 0...UInt8.max) }
        // A positive, non-zero serial: the top bit clear and the first byte set.
        bytes[0] = (bytes[0] & 0x7F) | 0x01
        return bytes
    }

    /// `bytes` as PEM with `label`, 64 characters a line.
    static func pem(_ bytes: [UInt8], label: String) -> String {
        let body = Data(bytes).base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN \(label)-----\n\(body)\n-----END \(label)-----\n"
    }
}
