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
// ABOUTME: Reads, creates and atomically replaces the files that hold serve's secrets and private state.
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

    /// The user id of root.
    static let rootUserID: uid_t = 0

    /// The mode a secret file is created with.
    static let fileMode: mode_t = 0o600

    /// The mode a directory `replace` creates is given.
    static let directoryMode: mode_t = 0o700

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
        let contents = try read(path: path, refusing: groupAndOtherBits)
        guard let text = String(data: contents, encoding: .utf8) else { throw LoadError.unreadable(path) }
        let secret = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard secret.count >= minimumLength else { throw LoadError.tooShort(path, minimum: minimumLength) }
        return secret
    }

    /// Read the bytes at `path` when the file can be trusted: a regular file
    /// (not a symlink) owned by this user, with none of `refusedBits` in its
    /// mode, in a directory only this user can change. With `rootMayOwn`, root
    /// may own the file and its directory too, as with a CA bundle in `/etc`:
    /// root can change any file anyway, so trusting it adds no one. A secret refuses
    /// `groupAndOtherBits`; a file that is public but must not be replaced by
    /// anyone else, such as a CA certificate, refuses `groupAndOtherWriteBits`.
    /// The file is opened once and both checked and read through that
    /// descriptor, so it cannot be swapped between the check and the read.
    ///
    /// - Throws: `LoadError` naming what is wrong with the file; a mode with a
    ///   refused bit is `permissionsTooOpen`.
    static func read(path: String, refusing refusedBits: mode_t, rootMayOwn: Bool = false) throws -> Data {
        let owners: Set<uid_t> = rootMayOwn ? [getuid(), rootUserID] : [getuid()]
        let directory = (path as NSString).deletingLastPathComponent
        var directoryInfo = stat()
        if stat(directory, &directoryInfo) == 0 {
            let mode = directoryInfo.st_mode & permissionBits
            guard owners.contains(directoryInfo.st_uid), mode & groupAndOtherWriteBits == 0 else {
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
        guard owners.contains(info.st_uid) else { throw LoadError.wrongOwner(path) }
        let permissions = info.st_mode & permissionBits
        guard permissions & refusedBits == 0 else {
            throw LoadError.permissionsTooOpen(path, mode: UInt16(permissions))
        }
        guard let contents = try? handle.readToEnd() else { throw LoadError.unreadable(path) }
        return contents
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

    /// Replace the file at `path` with `data`, readable by its owner alone. A
    /// reader sees the old contents or the new, never a mix: the bytes go to
    /// `<path>.<pid>.tmp`, created fresh with mode 0600, are flushed to disk,
    /// then renamed over `path`. A missing directory is created with mode
    /// 0700; an existing one must be the user's and writable by nobody else,
    /// as `load` requires.
    ///
    /// - Throws: `LoadError.directoryTooOpen` for a directory others can
    ///   change, `CocoaError` when the directory or the file cannot be written.
    static func replace(path: String, data: Data) throws {
        let directory = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(
            atPath: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: directoryMode)])
        var directoryInfo = stat()
        guard stat(directory, &directoryInfo) == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: directory])
        }
        let directoryPermissions = directoryInfo.st_mode & permissionBits
        guard directoryInfo.st_uid == getuid(), directoryPermissions & groupAndOtherWriteBits == 0 else {
            throw LoadError.directoryTooOpen(directory, mode: UInt16(directoryPermissions))
        }

        let temporary = "\(path).\(getpid()).tmp"
        // A temporary file left by an earlier process with this pid is stale.
        unlink(temporary)
        let descriptor = open(temporary, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, fileMode)
        guard descriptor >= 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: temporary])
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            guard fsync(descriptor) == 0 else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: temporary])
            }
            guard rename(temporary, path) == 0 else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path])
            }
        } catch {
            unlink(temporary)
            throw error
        }
        // The rename itself must outlive a power cut, or the old contents return.
        try flushDirectory(directory)
    }

    /// Remove the file at `path` and flush its directory, so it does not come
    /// back after a power cut. A file that is already gone is a success.
    ///
    /// - Throws: `CocoaError` when it is still there, or when its removal
    ///   could not be flushed.
    static func remove(path: String) throws {
        guard unlink(path) == 0 || errno == ENOENT else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path])
        }
        try flushDirectory((path as NSString).deletingLastPathComponent)
    }

    /// Put a rename or a removal in `directory` on disk. A directory that does not exist holds nothing to flush.
    private static func flushDirectory(_ directory: String) throws {
        let descriptor = open(directory, O_RDONLY | O_DIRECTORY)
        guard descriptor >= 0 else {
            if errno == ENOENT { return }
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: directory])
        }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: directory])
        }
    }
}
