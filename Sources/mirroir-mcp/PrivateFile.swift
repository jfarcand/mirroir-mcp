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
// ABOUTME: Reads and creates the files that hold serve's secrets: the bearer token and the viewer's VNC password.
// ABOUTME: A secret is read only from a regular file the user owns, readable by nobody else, in a directory only they can change.

import Darwin
import Foundation
import HelperLib

/// A file holding one secret line. Whoever reads it controls the phone within
/// what `permissions.json` allows, so it is created readable by its owner
/// alone and refused when anyone else could have read or replaced it.
enum PrivateFile {

    /// Permission bits that give anyone but the owner access.
    static let groupAndOtherBits: mode_t = 0o077

    /// Permission bits that let anyone but the owner write.
    static let groupAndOtherWriteBits: mode_t = 0o022

    /// The permission bits of a file mode, without its type.
    static let permissionBits: mode_t = 0o777

    /// The mode a secret file is created with.
    static let fileMode: mode_t = 0o600

    /// Why a secret file was refused. Each description names the fix.
    enum LoadError: LocalizedError, Equatable {
        case missing(String)
        case notRegularFile(String)
        case wrongOwner(String)
        case permissionsTooOpen(String, mode: UInt16)
        case directoryTooOpen(String, mode: UInt16)
        case tooShort(String, minimum: Int)
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .missing(let path):
                return "No file at \(path). Run `mirroir-mcp install-agent`, which creates it."
            case .notRegularFile(let path):
                return "\(path) is not a regular file."
            case .wrongOwner(let path):
                return "\(path) is not owned by you."
            case .permissionsTooOpen(let path, let mode):
                return "\(path) is readable by other users (mode \(String(mode, radix: 8))). "
                    + "Run: chmod 600 \(path)"
            case .directoryTooOpen(let directory, let mode):
                return "\(directory) can be changed by other users (mode \(String(mode, radix: 8))), so the "
                    + "secret in it cannot be trusted. Run: chmod 700 \(directory)"
            case .tooShort(let path, let minimum):
                return "\(path) holds fewer than \(minimum) characters."
            case .unreadable(let path):
                return "\(path) could not be read."
            }
        }
    }

    /// Read the secret at `path`, refusing a file anyone else could have read
    /// or replaced: it must be a regular file (not a symlink), owned by this
    /// user, with no group or other permission bits, in a directory only this
    /// user can change. The file is opened once and both checked and read
    /// through that descriptor, so it cannot be swapped between the check and
    /// the read. Surrounding whitespace is dropped.
    ///
    /// - Throws: `LoadError` naming what is wrong with the file.
    static func load(path: String, minimumLength: Int) throws -> String {
        let directory = (path as NSString).deletingLastPathComponent
        var directoryInfo = stat()
        if stat(directory, &directoryInfo) == 0 {
            let mode = directoryInfo.st_mode & permissionBits
            guard directoryInfo.st_uid == getuid(), mode & groupAndOtherWriteBits == 0 else {
                throw LoadError.directoryTooOpen(directory, mode: UInt16(mode))
            }
        }

        // O_NOFOLLOW refuses a symlink; O_NONBLOCK keeps a FIFO from hanging the open.
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            switch errno {
            case ENOENT: throw LoadError.missing(path)
            case ELOOP: throw LoadError.notRegularFile(path)
            default: throw LoadError.unreadable(path)
            }
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw LoadError.unreadable(path) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw LoadError.notRegularFile(path) }
        guard info.st_uid == getuid() else { throw LoadError.wrongOwner(path) }
        let permissions = info.st_mode & permissionBits
        guard permissions & groupAndOtherBits == 0 else {
            throw LoadError.permissionsTooOpen(path, mode: UInt16(permissions))
        }
        guard let contents = try? handle.readToEnd(),
              let text = String(data: contents, encoding: .utf8) else {
            throw LoadError.unreadable(path)
        }
        let secret = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard secret.count >= minimumLength else { throw LoadError.tooShort(path, minimum: minimumLength) }
        return secret
    }

    /// Create a secret file at `path` holding `secret` and a newline, readable
    /// by its owner alone. An existing file is left untouched.
    ///
    /// - Returns: false when a file already exists there.
    /// - Throws: `CocoaError` when the directory or the file cannot be written.
    static func create(path: String, secret: String) throws -> Bool {
        let directory = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let descriptor = open(path, O_CREAT | O_EXCL | O_WRONLY, fileMode)
        guard descriptor >= 0 else {
            if errno == EEXIST { return false }
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path])
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: Data((secret + "\n").utf8))
        return true
    }
}
