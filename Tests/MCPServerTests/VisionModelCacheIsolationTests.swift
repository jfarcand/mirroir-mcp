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
// ABOUTME: Tests the per-build Vision cache folder: its name, which old folders are stale, and preparing a caches folder.
// ABOUTME: carnet#128: two builds sharing one folder evicted each other's compiled model.

import Darwin
import Foundation
import XCTest
@testable import mirroir_mcp

final class VisionModelCacheIsolationTests: XCTestCase {

    private let buildID = UUID(uuidString: "957159E7-4827-3711-A9C4-7814871B4E03")!
    private let otherBuildID = UUID(uuidString: "0A1B2C3D-4E5F-6071-8293-A4B5C6D7E8F9")!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testTheFolderIsNamedAfterTheExecutableAndItsBuild() {
        XCTAssertEqual(VisionModelCacheIsolation.cacheName(executableName: "mirroir-mcp", buildID: buildID),
                       "mirroir-mcp-957159e74827")
    }

    func testOnlyOldFoldersOfOtherBuildsAreStale() {
        let old = now.addingTimeInterval(-VisionModelCacheIsolation.retention - 60)
        let recent = now.addingTimeInterval(-60)
        let entries: [(name: String, modified: Date)] = [
            ("mirroir-mcp-957159e74827", old),      // this build: always kept
            ("mirroir-mcp-0a1b2c3d4e5f", old),      // another build, not started in the retention: stale
            ("mirroir-mcp-aaaaaaaaaaaa", recent),   // another build started lately: kept
            ("mirroir-mcp", old),                   // the folder every build shared before: not ours to judge
            ("mirroir-mcp-soak", old),              // not a build name
            ("mirroir-mcp-0a1b2c3d4e5", old),       // one character short
            ("mirroir-mcp-0a1b2c3d4e5g", old),      // not hex
            ("dev.mirroir.serve", old),
            ("com.apple.Safari", old),
        ]
        let stale = VisionModelCacheIsolation.staleFolders(
            entries: entries, executableName: "mirroir-mcp", keep: "mirroir-mcp-957159e74827", now: now)
        XCTAssertEqual(stale, ["mirroir-mcp-0a1b2c3d4e5f"])
    }

    func testPrepareMarksThisBuildAndRemovesOnlyStaleFolders() throws {
        let caches = FileManager.default.temporaryDirectory
            .appendingPathComponent("vision-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: caches) }
        let old = now.addingTimeInterval(-VisionModelCacheIsolation.retention - 60)
        let staleName = VisionModelCacheIsolation.cacheName(executableName: "mirroir-mcp", buildID: otherBuildID)
        for (name, modified) in [(staleName, old), ("mirroir-mcp", old), ("mirroir-mcp-bbbbbbbbbbbb", now)] {
            let folder = caches.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: folder.path)
        }

        let name = VisionModelCacheIsolation.prepare(
            caches: caches, executableName: "mirroir-mcp", buildID: buildID, now: now)

        XCTAssertEqual(name, "mirroir-mcp-957159e74827")
        let remaining = try FileManager.default.contentsOfDirectory(atPath: caches.path).sorted()
        XCTAssertEqual(remaining, ["mirroir-mcp", "mirroir-mcp-957159e74827", "mirroir-mcp-bbbbbbbbbbbb"])
        let marked = try FileManager.default.attributesOfItem(
            atPath: caches.appendingPathComponent(name).path)[.modificationDate] as? Date
        XCTAssertEqual(try XCTUnwrap(marked).timeIntervalSince1970, now.timeIntervalSince1970, accuracy: 1)
    }

    func testPrepareRefreshesThisBuildsFolderSoItIsNeverStale() throws {
        let caches = FileManager.default.temporaryDirectory
            .appendingPathComponent("vision-cache-\(UUID().uuidString)")
        let own = caches.appendingPathComponent("mirroir-mcp-957159e74827")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: caches) }
        let old = now.addingTimeInterval(-VisionModelCacheIsolation.retention - 60)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: own.path)

        VisionModelCacheIsolation.prepare(caches: caches, executableName: "mirroir-mcp", buildID: buildID, now: now)

        let marked = try FileManager.default.attributesOfItem(atPath: own.path)[.modificationDate] as? Date
        XCTAssertEqual(try XCTUnwrap(marked).timeIntervalSince1970, now.timeIntervalSince1970, accuracy: 1)
    }

    /// A live process of an old build holds its folder's lock, so the sweep
    /// leaves the folder however old it looks; once the lock is gone it goes.
    func testAFolderHeldByALiveProcessIsNeverRemoved() throws {
        let caches = FileManager.default.temporaryDirectory
            .appendingPathComponent("vision-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: caches) }
        let oldBuild = caches.appendingPathComponent(
            VisionModelCacheIsolation.cacheName(executableName: "mirroir-mcp", buildID: otherBuildID))
        let old = now.addingTimeInterval(-VisionModelCacheIsolation.retention - 60)
        let held = try XCTUnwrap(VisionModelCacheIsolation.markInUse(oldBuild, now: old))

        VisionModelCacheIsolation.prepare(caches: caches, executableName: "mirroir-mcp", buildID: buildID, now: now)
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldBuild.path), "a live build's folder was removed")

        close(held)
        VisionModelCacheIsolation.prepare(caches: caches, executableName: "mirroir-mcp", buildID: buildID, now: now)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldBuild.path), "an unused old folder stayed")
    }

    /// A folder removed under a process is made again when it marks it, and
    /// the lock it then holds is on the file that is on disk.
    func testMarkingAfterARemovalLocksTheFolderOnDisk() throws {
        let caches = FileManager.default.temporaryDirectory
            .appendingPathComponent("vision-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: caches) }
        let folder = caches.appendingPathComponent("mirroir-mcp-957159e74827")
        close(try XCTUnwrap(VisionModelCacheIsolation.markInUse(folder, now: now)))
        XCTAssertTrue(VisionModelCacheIsolation.removeIfUnused(folder))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))

        let held = try XCTUnwrap(VisionModelCacheIsolation.markInUse(folder, now: now))
        defer { close(held) }
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: folder.appendingPathComponent(VisionModelCacheIsolation.lockFileName).path))
        XCTAssertFalse(VisionModelCacheIsolation.removeIfUnused(folder), "a held folder was removed")
    }

    /// The running test binary has an LC_UUID like any linked Mach-O, and it
    /// does not change between reads.
    func testTheMainExecutableHasABuildUUID() throws {
        let first = try XCTUnwrap(VisionModelCacheIsolation.mainExecutableUUID())
        XCTAssertEqual(VisionModelCacheIsolation.mainExecutableUUID(), first)
    }
}
