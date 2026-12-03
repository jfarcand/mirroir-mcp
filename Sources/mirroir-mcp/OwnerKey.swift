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
// ABOUTME: The owner key: the one secret that proves, on the authorize page, that the person approving is the Mac's owner.
// ABOUTME: 128 random bits shown once in base32 groups; only its SHA-256 is stored, in a 0600 file under the OAuth directory.

import Foundation

/// Shaped like `ServeToken`, but the key itself is never stored: it is printed
/// once for the owner's password manager, and the server keeps its hash.
/// Dashes, spaces and letter case do not matter when it is typed back.
enum OwnerKey {

    /// Random bytes in a key: 128 bits.
    static let byteCount = 16

    /// Characters between two dashes in the printed key.
    static let groupLength = 4

    /// The RFC 4648 base32 alphabet: no 0/O or 1/I to misread.
    static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    /// Bits one base32 character carries.
    private static let bitsPerCharacter = 5

    /// The hash file's name in the OAuth directory.
    static let fileName = "owner-key.sha256"

    /// Length of the stored hex hash.
    static let hashLength = 64

    /// The hash file of the OAuth directory `directory`.
    static func path(in directory: String) -> String {
        directory + "/" + fileName
    }

    /// A fresh key, e.g. `K7QX-M2PA-…-Q4`.
    static func generate() -> String {
        let characters = base32(OAuthSecret.randomBytes(byteCount))
        return stride(from: 0, to: characters.count, by: groupLength)
            .map { String(characters[$0..<min($0 + groupLength, characters.count)]) }
            .joined(separator: "-")
    }

    /// The key as typed, reduced to its characters: upper case, no dashes or spaces.
    static func normalized(_ typed: String) -> String {
        typed.uppercased().filter { $0 != "-" && !$0.isWhitespace }
    }

    /// The hash stored for `key`.
    static func hash(_ key: String) -> String {
        OAuthSecret.hash(normalized(key))
    }

    /// Store `key`'s hash in `directory`, replacing any earlier one.
    ///
    /// - Throws: whatever `PrivateFile.replace` throws.
    static func store(_ key: String, in directory: String) throws {
        try PrivateFile.replace(path: path(in: directory), data: Data((hash(key) + "\n").utf8))
    }

    /// The stored hash, read through `PrivateFile`'s rules.
    ///
    /// - Throws: `PrivateFile.LoadError`; `.missing` when no key was made.
    static func storedHash(in directory: String) throws -> String {
        try PrivateFile.load(path: path(in: directory), minimumLength: hashLength)
    }

    /// Whether a key exists for `directory`.
    static func exists(in directory: String) -> Bool {
        FileManager.default.fileExists(atPath: path(in: directory))
    }

    /// Whether `typed` is the key `storedHash` was made from, compared in constant time.
    static func matches(typed: String, storedHash: String) -> Bool {
        ServeToken.matches(presented: hash(typed), expected: storedHash)
    }

    private static func base32(_ bytes: [UInt8]) -> [Character] {
        var characters: [Character] = []
        var buffer = 0
        var bits = 0
        for byte in bytes {
            buffer = (buffer << 8) | Int(byte)
            bits += 8
            while bits >= bitsPerCharacter {
                bits -= bitsPerCharacter
                characters.append(alphabet[(buffer >> bits) & 0x1F])
            }
            buffer &= (1 << bits) - 1
        }
        if bits > 0 {
            characters.append(alphabet[(buffer << (bitsPerCharacter - bits)) & 0x1F])
        }
        return characters
    }
}
