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
// ABOUTME: The VNC password native viewer clients type: eight characters in a private file, created by install-agent.
// ABOUTME: Read with the same ownership and permission checks as the serve token, and never printed or logged.

import Foundation
import HelperLib

/// The password of the native VNC port. VNC Authentication keys DES with the
/// first eight characters only, so eight is both the length generated and the
/// shortest accepted; anything past the eighth is ignored by every client.
/// That is brute-forceable over a fast link, which is why the port listens on
/// loopback only and `ViewerAuthThrottle` brakes wrong guesses.
enum ViewerPassword {

    /// Characters VNC Authentication uses.
    static let length = RFBVNCAuth.keyLength

    /// Characters a generated password is drawn from: letters and digits
    /// without the ones that read alike (0/O, 1/l/I).
    static let alphabet = Array("abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    /// `~/.mirroir-mcp/viewer-password`.
    static var defaultPath: String {
        PermissionPolicy.globalConfigDir + "/viewer-password"
    }

    /// Read the password at `path` through `PrivateFile.load`.
    ///
    /// - Throws: `PrivateFile.LoadError` naming what is wrong with the file.
    static func load(path: String) throws -> String {
        try PrivateFile.load(path: path, minimumLength: length)
    }

    /// Create a password file at `path` with a fresh password, readable by its
    /// owner alone. An existing file is left untouched.
    ///
    /// - Returns: false when a file already exists there.
    static func create(path: String) throws -> Bool {
        try PrivateFile.create(path: path, secret: generate())
    }

    /// A fresh password of `length` characters from `alphabet`.
    static func generate() -> String {
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in alphabet[Int.random(in: alphabet.indices, using: &generator)] })
    }
}
