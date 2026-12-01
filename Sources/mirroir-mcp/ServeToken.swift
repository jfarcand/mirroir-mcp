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
// ABOUTME: The bearer token `mirroir-mcp serve` requires on every request: created once, read from a private file.
// ABOUTME: The file must be a regular file owned by the user and readable by nobody else, or the server refuses to start.

import Foundation
import HelperLib

/// The shared secret between `mirroir-mcp serve` and its client. Whoever holds
/// it controls the phone within what `permissions.json` allows, so it lives in
/// a file only its owner can read and is never printed or logged.
enum ServeToken {

    /// Shortest token accepted, in characters.
    static let minimumLength = 32

    /// Random bytes in a generated token; written as twice as many hex digits.
    static let generatedByteCount = 32

    /// `~/.mirroir-mcp/serve-token`.
    static var defaultPath: String {
        PermissionPolicy.globalConfigDir + "/serve-token"
    }

    /// Read the token at `path` through `PrivateFile.load`, which refuses a
    /// file anyone else could have read or replaced.
    ///
    /// - Throws: `PrivateFile.LoadError` naming what is wrong with the file.
    static func load(path: String) throws -> String {
        try PrivateFile.load(path: path, minimumLength: minimumLength)
    }

    /// Create a token file at `path` with a fresh random token, readable by its
    /// owner alone. An existing file is left untouched.
    ///
    /// - Returns: false when a file already exists there.
    /// - Throws: `CocoaError` when the directory or the file cannot be written.
    static func create(path: String) throws -> Bool {
        try PrivateFile.create(path: path, secret: generate())
    }

    /// A fresh token: `generatedByteCount` random bytes as lower-case hex.
    static func generate() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<generatedByteCount)
            .map { _ in UInt8.random(in: .min ... .max, using: &generator) }
            .map { String($0, radix: 16).leftPadded(to: 2) }
            .joined()
    }

    /// Whether `presented` is the expected token. Every byte is compared
    /// whatever the outcome, so the time taken says nothing about where a
    /// wrong token first differs.
    static func matches(presented: String, expected: String) -> Bool {
        let given = Array(presented.utf8)
        let wanted = Array(expected.utf8)
        var difference = UInt8(given.count == wanted.count ? 0 : 1)
        for index in wanted.indices {
            difference |= wanted[index] ^ (index < given.count ? given[index] : 0)
        }
        return difference == 0
    }
}

private extension String {
    /// The string with leading zeros up to `width` characters.
    func leftPadded(to width: Int) -> String {
        String(repeating: "0", count: max(0, width - count)) + self
    }
}
