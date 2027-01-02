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
// ABOUTME: Where sharing keeps its state: a private directory of its own, apart from the applications' authorizations.
// ABOUTME: Reads refuse a file of another version, so a guest is never let in by something this version does not understand.

import Foundation
import HelperLib

/// The files of `~/.mirroir-mcp/sharing/`. They follow the rules of
/// `OAuthStateFile`: mode 0600 in a 0700 directory, every change under the
/// directory's lock, every write an atomic replacement.
enum SharingStateFile {

    /// `~/.mirroir-mcp/sharing`.
    static var defaultDirectory: String {
        PermissionPolicy.globalConfigDir + "/sharing"
    }

    /// The live shares.
    static let sharesFileName = "shares.json"

    /// The history of sharing (`ShareLog`).
    static let logFileName = "share-log.json"

    /// The browsers signed in as the owner (`OwnerBrowserStore`).
    static let browsersFileName = "browsers.json"

    /// The live shares at `path`; no share when there is no file.
    ///
    /// - Throws: `PrivateFile.LoadError` for a file anyone else could have
    ///   changed, `OAuthStateFile.StateError.malformed` for one that does not
    ///   decode, is of another version, or names a share twice.
    static func readShares(from path: String) throws -> SharesFile {
        guard let file = try OAuthStateFile.read(SharesFile.self, from: path) else { return SharesFile() }
        guard file.version == SharesFile.currentVersion,
              Set(file.shares.map(\.id)).count == file.shares.count else {
            throw OAuthStateFile.StateError.malformed(path)
        }
        return file
    }
}
