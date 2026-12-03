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
// ABOUTME: Where serve's OAuth state lives on disk and how it is read and written: private JSON files under one flock.
// ABOUTME: The server and the `auth` command share the files, so every change is lock, re-read, apply, then atomic replace.

import Darwin
import Foundation
import HelperLib

/// The files of `~/.mirroir-mcp/oauth/`. Every file is created mode 0600 in a
/// 0700 directory through `PrivateFile`, and read only when `PrivateFile`'s
/// owner and permission rules hold. Two processes write them (the running
/// server and the `auth` command), so a writer holds `state.lock` from the
/// moment it re-reads a file until its replacement is renamed into place.
enum OAuthStateFile {

    /// `~/.mirroir-mcp/oauth`.
    static var defaultDirectory: String {
        PermissionPolicy.globalConfigDir + "/oauth"
    }

    /// The registered clients.
    static let clientsFileName = "clients.json"
    /// The grants and their refresh-token families.
    static let grantsFileName = "grants.json"
    /// The file every writer holds an exclusive `flock` on.
    static let lockFileName = "state.lock"

    /// Why the state could not be read or written.
    enum StateError: LocalizedError, Equatable {
        /// The lock file could not be opened or locked.
        case lockUnavailable(String)
        /// The file is not the JSON this version writes.
        case malformed(String)

        var errorDescription: String? {
            switch self {
            case .lockUnavailable(let path): return "Cannot lock \(path)."
            case .malformed(let path): return "\(path) is not valid OAuth state; move it aside and try again."
            }
        }
    }

    /// What identifies one version of a file: replaced files get a new inode,
    /// edited ones a new time or size.
    struct Stamp: Equatable, Sendable {
        let inode: UInt64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let size: Int64
    }

    /// The stamp of the file at `path`, or nil when there is none.
    static func stamp(of path: String) -> Stamp? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return Stamp(inode: UInt64(info.st_ino), modifiedSeconds: info.st_mtimespec.tv_sec,
                     modifiedNanoseconds: info.st_mtimespec.tv_nsec, size: Int64(info.st_size))
    }

    /// Decode the file at `path`, or nil when there is none.
    ///
    /// - Throws: `PrivateFile.LoadError` for a file anyone else could have
    ///   read or replaced, `StateError.malformed` for one that does not decode.
    static func read<Value: Decodable>(_ type: Value.Type, from path: String) throws -> Value? {
        let text: String
        do {
            text = try PrivateFile.load(path: path, minimumLength: 0)
        } catch PrivateFile.LoadError.missing {
            return nil
        }
        do {
            return try decoder.decode(type, from: Data(text.utf8))
        } catch {
            throw StateError.malformed(path)
        }
    }

    /// Replace the file at `path` with `value`, atomically, mode 0600.
    ///
    /// - Throws: whatever `PrivateFile.replace` throws.
    static func write<Value: Encodable>(_ value: Value, to path: String) throws {
        try PrivateFile.replace(path: path, data: try encoder.encode(value))
    }

    /// Run `body` holding the exclusive lock of `directory`, creating the
    /// directory (0700) and its lock file (0600) when missing. Blocks while
    /// the other process holds it; writers hold it only for one file write.
    ///
    /// - Throws: `StateError.lockUnavailable`, or whatever `body` throws.
    static func withExclusiveLock<Result>(in directory: String, _ body: () throws -> Result) throws -> Result {
        try FileManager.default.createDirectory(
            atPath: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: PrivateFile.directoryMode)])
        let path = directory + "/" + lockFileName
        let descriptor = open(path, O_CREAT | O_RDWR | O_NOFOLLOW, PrivateFile.fileMode)
        guard descriptor >= 0 else { throw StateError.lockUnavailable(path) }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw StateError.lockUnavailable(path) }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()
}
