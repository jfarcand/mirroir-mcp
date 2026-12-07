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
// ABOUTME: Gives each build of this binary its own Vision model cache folder, named after the build's LC_UUID.
// ABOUTME: Builds sharing one folder evict each other's compiled model: ~50 s recompiles and e5rtError 13 (carnet#128).

import Foundation
import MachO

/// Names this process after its build, so Apple Vision keeps the build's
/// compiled text model in a folder no other build writes to.
///
/// On macOS 27 Vision compiles its text model into
/// `~/Library/Caches/<process name>/com.apple.e5rt.e5bundlecache` and keeps
/// one compiled model per folder, keyed by the binary's bytes. Two builds of
/// `mirroir-mcp` (an upgrade while a server runs, or two checkouts) therefore
/// take turns: each read by the other build recompiles, about 50 s, and
/// removes the model the first build loaded, so every later read in that
/// process fails with `e5rtError(... 13)` (measured on macOS 27.2.1,
/// 2026-12-07). A process named `<executable>-<build>` gets its own folder:
/// copies of one build (the `run/<pid>` copy, the fresh-process reader, a
/// `test` run) share it, and other builds never touch it.
///
/// A process with a bundle identifier is left alone: Vision names its folder
/// after the bundle (`dev.mirroir.serve`), not the process.
enum VisionModelCacheIsolation {

    /// Hex characters of the build's UUID kept in the folder name.
    static let buildIDLength = 12

    /// How long a build's folder stays after the last process of that build
    /// started; a folder older than this belongs to a build no longer run.
    static let retention: TimeInterval = 14 * 24 * 60 * 60

    /// The file in each build's folder that its live processes hold a shared lock on.
    static let lockFileName = "in-use.lock"

    /// Tries at locking this build's folder, each after a sweep may have removed it.
    static let lockAttempts = 3

    /// The process name, and so the cache folder, for `executableName` built as `buildID`.
    static func cacheName(executableName: String, buildID: UUID) -> String {
        let hex = buildID.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return "\(executableName)-\(hex.prefix(buildIDLength))"
    }

    /// The folders among `entries` that other builds of `executableName` left
    /// behind and no process of theirs has started in `retention`; a live
    /// process's lock still keeps its folder (`removeIfUnused`). Only names
    /// of the shape `cacheName` makes are candidates; `keep` never is.
    static func staleFolders(entries: [(name: String, modified: Date)], executableName: String,
                             keep: String, now: Date) -> [String] {
        let prefix = executableName + "-"
        return entries.filter { entry in
            guard entry.name != keep, entry.name.hasPrefix(prefix) else { return false }
            let suffix = entry.name.dropFirst(prefix.count)
            guard suffix.count == buildIDLength, suffix.allSatisfy(\.isHexDigit) else { return false }
            return now.timeIntervalSince(entry.modified) > retention
        }.map(\.name)
    }

    /// Rename this process after its build, mark its folder as in use, and
    /// remove the folders of builds no longer run. Call before anything in
    /// the process uses Vision.
    static func isolate() {
        guard Bundle.main.bundleIdentifier == nil, let buildID = mainExecutableUUID(),
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        else { return }
        let executableName = ProcessInfo.processInfo.processName
        ProcessInfo.processInfo.processName = prepare(
            caches: caches, executableName: executableName, buildID: buildID, now: Date())
    }

    /// Mark this build's folder under `caches` as in use, remove the stale
    /// folders of other builds, and return this build's folder name.
    @discardableResult
    static func prepare(caches: URL, executableName: String, buildID: UUID, now: Date) -> String {
        let name = cacheName(executableName: executableName, buildID: buildID)
        markInUse(caches.appendingPathComponent(name), now: now)
        removeStaleFolders(in: caches, executableName: executableName, keep: name, now: now)
        return name
    }

    /// The LC_UUID the linker wrote into the main executable: one per build,
    /// the same in every copy of that build.
    static func mainExecutableUUID() -> UUID? {
        guard let header = _dyld_get_image_header(0), header.pointee.magic == MH_MAGIC_64 else { return nil }
        var cursor = UnsafeRawPointer(header).advanced(by: MemoryLayout<mach_header_64>.size)
        for _ in 0..<header.pointee.ncmds {
            let command = cursor.load(as: load_command.self)
            if command.cmd == UInt32(LC_UUID) {
                return UUID(uuid: cursor.load(as: uuid_command.self).uuid)
            }
            cursor = cursor.advanced(by: Int(command.cmdsize))
        }
        return nil
    }

    /// Create `folder`, date it `now`, and hold a shared lock on its
    /// `lockFileName` for the life of the process. The descriptor is never
    /// closed on purpose: the lock is what tells another build's sweep that
    /// this folder is in use, however long this process runs.
    @discardableResult
    static func markInUse(_ folder: URL, now: Date) -> Int32? {
        let manager = FileManager.default
        let lockPath = folder.appendingPathComponent(lockFileName).path
        for _ in 0..<lockAttempts {
            do {
                try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch {
                DebugLog.persist("startup", "Vision cache folder \(folder.path) not made: \(error)")
                return nil
            }
            let descriptor = open(lockPath, O_RDONLY | O_CREAT | O_CLOEXEC, S_IRUSR | S_IWUSR)
            guard descriptor >= 0 else { continue }
            // A sweep that held the exclusive lock may have removed the folder
            // while this process waited: lock only the file still on disk.
            guard flock(descriptor, LOCK_SH) == 0, isStillLinked(descriptor, at: lockPath) else {
                close(descriptor)
                continue
            }
            // Dated last: making the lock file changes the folder's date.
            do {
                try manager.setAttributes([.modificationDate: now], ofItemAtPath: folder.path)
            } catch {
                DebugLog.persist("startup", "Vision cache folder \(folder.path) not dated: \(error)")
            }
            return descriptor
        }
        DebugLog.persist("startup", "Vision cache folder \(folder.path) not locked")
        return nil
    }

    /// Whether `path` still names the file open as `descriptor`.
    private static func isStillLinked(_ descriptor: Int32, at path: String) -> Bool {
        var open = stat()
        var onDisk = stat()
        guard fstat(descriptor, &open) == 0, stat(path, &onDisk) == 0 else { return false }
        return open.st_dev == onDisk.st_dev && open.st_ino == onDisk.st_ino
    }

    /// Remove `folder` unless a live process holds its lock. The exclusive
    /// lock is held through the removal, so a process starting meanwhile
    /// waits, finds its lock file gone and makes the folder again.
    static func removeIfUnused(_ folder: URL) -> Bool {
        let descriptor = open(folder.appendingPathComponent(lockFileName).path, O_RDONLY | O_CLOEXEC)
        if descriptor >= 0 {
            defer { close(descriptor) }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return false }
        }
        do {
            try FileManager.default.removeItem(at: folder)
            return true
        } catch {
            DebugLog.persist("startup", "Vision cache folder \(folder.lastPathComponent) not removed: \(error)")
            return false
        }
    }

    private static func removeStaleFolders(in caches: URL, executableName: String, keep: String, now: Date) {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: caches.path) else { return }
        let entries = names.compactMap { name -> (name: String, modified: Date)? in
            let path = caches.appendingPathComponent(name).path
            guard let modified = (try? manager.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            else { return nil }
            return (name, modified)
        }
        for name in staleFolders(entries: entries, executableName: executableName, keep: keep, now: now) {
            if removeIfUnused(caches.appendingPathComponent(name)) {
                DebugLog.persist("startup", "removed the Vision cache folder of an old build: \(name)")
            }
        }
    }
}
