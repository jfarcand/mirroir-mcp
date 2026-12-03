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
// ABOUTME: Mints the random values the OAuth server hands out (codes, tokens, client secrets) and hashes them for storage.
// ABOUTME: Only a value's SHA-256 is ever kept; the prefix on each kind lets secret scanners and log redaction spot it.

import CryptoKit
import Foundation

/// The bearer values of the authorization server. Each is 256 random bits,
/// base64url without padding, behind a prefix naming its kind. Stores keep
/// the SHA-256 of a value, never the value: for 256-bit random input a plain
/// hash is as good as a keyed one, and the stored hashes give nothing away.
enum OAuthSecret {

    /// What a value is, written as its prefix.
    enum Kind: String, CaseIterable, Sendable {
        case accessToken = "mirroir_at_"
        case refreshToken = "mirroir_rt_"
        case authorizationCode = "mirroir_ac_"
        case clientSecret = "mirroir_cs_"
    }

    /// Random bytes in every minted value.
    static let byteCount = 32

    /// A fresh value of `kind`.
    static func generate(_ kind: Kind) -> String {
        kind.rawValue + base64URL(randomBytes(byteCount))
    }

    /// `count` bytes from the system's cryptographic random source.
    static func randomBytes(_ count: Int) -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    }

    /// The lower-case hex SHA-256 of `value`'s UTF-8 bytes: the form every store keeps.
    static func hash(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// `bytes` as base64url without padding (RFC 4648 §5).
    static func base64URL<Bytes: Sequence>(_ bytes: Bytes) -> String where Bytes.Element == UInt8 {
        Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Whether `presented` hashes to `storedHash`, compared in constant time.
    static func matches(presented: String, storedHash: String) -> Bool {
        ServeToken.matches(presented: hash(presented), expected: storedHash)
    }
}
