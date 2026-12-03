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
// ABOUTME: Proof Key for Code Exchange (RFC 7636), S256 only: the shape of a challenge and a verifier, and the check between them.
// ABOUTME: A plain challenge is refused, so a code stolen in transit is useless without the verifier only the client holds.

import CryptoKit
import Foundation

/// PKCE as OAuth 2.1 requires it: every authorization request carries an S256
/// challenge and every code exchange the verifier it was made from.
enum PKCE {

    /// The only method accepted. `plain` would put the verifier itself in the
    /// front channel.
    static let method = "S256"

    /// Shortest and longest challenge or verifier, in characters (RFC 7636 §4.1).
    static let lengthRange = 43...128

    /// The characters a verifier or challenge may hold: RFC 3986 unreserved.
    private static let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".utf8)

    /// Whether `value` has the length and alphabet of a verifier or an S256
    /// challenge (base64url of a 32-byte hash is 43 characters of the same set).
    static func isWellFormed(_ value: String) -> Bool {
        lengthRange.contains(value.utf8.count) && value.utf8.allSatisfy(allowed.contains)
    }

    /// The S256 challenge of `verifier`: base64url(SHA-256(verifier)), unpadded.
    static func challenge(for verifier: String) -> String {
        OAuthSecret.base64URL(SHA256.hash(data: Data(verifier.utf8)))
    }

    /// Whether `verifier` is well formed and hashes to `challenge`, compared
    /// in constant time.
    static func verify(verifier: String, challenge expected: String) -> Bool {
        guard isWellFormed(verifier) else { return false }
        return ServeToken.matches(presented: challenge(for: verifier), expected: expected)
    }
}
