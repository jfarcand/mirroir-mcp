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
// ABOUTME: The bytes a device signs to attach or enrol on a relay tunnel, its RFC 7638 key thumbprint and fingerprint, and ES256 checks.
// ABOUTME: Pure: the signing key sits behind RelayDeviceKey, so this never holds private key material.

import CryptoKit
import Foundation

/// The handshake's signature: ECDSA over P-256 with SHA-256, `r` then `s`.
enum RelayTunnelSignature {

    /// The context that starts the signed bytes: the ASCII name and one zero byte.
    static let context: [UInt8] = Array("mirroir-relay/tunnel/auth".utf8) + [0x00]

    /// The exact JSON whose SHA-256 is the thumbprint of `publicKey`, an
    /// uncompressed SEC 1 point, or nil when it is not one.
    static func thumbprintInput(publicKey: [UInt8]) -> String? {
        guard publicKey.count == RelayTunnelLimits.publicKeySize,
              publicKey.first == RelayTunnelLimits.uncompressedPointPrefix else { return nil }
        let size = RelayTunnelLimits.coordinateSize
        let x = OAuthSecret.base64URL(publicKey[1...size])
        let y = OAuthSecret.base64URL(publicKey[(size + 1)...])
        return #"{"crv":"P-256","kty":"EC","x":"\#(x)","y":"\#(y)"}"#
    }

    /// The RFC 7638 SHA-256 thumbprint of `publicKey`: 32 raw bytes.
    static func thumbprint(publicKey: [UInt8]) -> [UInt8]? {
        thumbprintInput(publicKey: publicKey).map { Array(SHA256.hash(data: Data($0.utf8))) }
    }

    /// The thumbprint of `key` as an enrolment record writes it: base64url, no padding.
    static func thumbprintText(of key: any RelayDeviceKey) -> String {
        OAuthSecret.base64URL(thumbprint(publicKey: key.publicKey) ?? [])
    }

    /// How many bytes of the thumbprint a fingerprint shows, and in groups of how many.
    static let fingerprintBytes = 8
    static let fingerprintGroupBytes = 2

    /// The fingerprint a person compares on two screens: the first bytes of the thumbprint
    /// of `publicKey` in lowercase hexadecimal, in groups (`0ceb-f1bc-9880-748a`). Nil when
    /// the key is not an uncompressed SEC 1 point.
    static func fingerprint(publicKey: [UInt8]) -> String? {
        guard let thumbprint = thumbprint(publicKey: publicKey) else { return nil }
        let shown = Array(thumbprint.prefix(fingerprintBytes))
        return stride(from: 0, to: shown.count, by: fingerprintGroupBytes).map { start in
            shown[start..<min(start + fingerprintGroupBytes, shown.count)]
                .map { String(format: "%02x", $0) }.joined()
        }.joined(separator: "-")
    }

    /// The bytes the device signs, or nil when a field has the wrong size.
    ///
    /// - Parameters:
    ///   - mode: The mode of HELLO.
    ///   - relayHostname: The relay hostname of CHALLENGE.
    ///   - nonce: The nonce of CHALLENGE.
    ///   - publicKey: The device public key of HELLO.
    ///   - enrolmentToken: The token of AUTH; empty for ATTACH, where its hash is 32 zero bytes.
    static func signedBytes(mode: RelayTunnelFrame.Mode, relayHostname: String, nonce: [UInt8],
                            publicKey: [UInt8], enrolmentToken: [UInt8]) -> [UInt8]? {
        let hostname = Array(relayHostname.utf8)
        guard RelayHostname.isValid(hostname), nonce.count == RelayTunnelLimits.nonceSize,
              let thumbprint = thumbprint(publicKey: publicKey) else { return nil }
        let tokenHash = enrolmentToken.isEmpty
            ? [UInt8](repeating: 0, count: SHA256.byteCount)
            : Array(SHA256.hash(data: Data(enrolmentToken)))
        return context + [RelayTunnelLimits.version, mode.rawValue, UInt8(hostname.count)] + hostname
            + nonce + thumbprint + tokenHash
    }

    /// Whether `signature` (`r` then `s`) is `publicKey`'s signature of
    /// `signedBytes`. Both the low and the high value of `s` are accepted.
    static func verify(signature: [UInt8], over signedBytes: [UInt8], publicKey: [UInt8]) -> Bool {
        guard signature.count == RelayTunnelLimits.signatureSize,
              let key = try? P256.Signing.PublicKey(x963Representation: Data(publicKey)),
              let parsed = try? P256.Signing.ECDSASignature(rawRepresentation: Data(signature)) else { return false }
        return key.isValidSignature(parsed, for: Data(signedBytes))
    }

    /// Whether `publicKey` is an uncompressed SEC 1 point on P-256.
    static func isValidPublicKey(_ publicKey: [UInt8]) -> Bool {
        publicKey.count == RelayTunnelLimits.publicKeySize
            && publicKey.first == RelayTunnelLimits.uncompressedPointPrefix
            && (try? P256.Signing.PublicKey(x963Representation: Data(publicKey))) != nil
    }
}
