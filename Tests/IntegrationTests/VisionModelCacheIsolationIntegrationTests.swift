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
// ABOUTME: Runs the built mirroir-mcp binary and checks it marks a Vision cache folder named after its own build.
// ABOUTME: carnet#128: each build keeps its compiled text model apart, so builds never evict each other's.

import Foundation
import XCTest
@testable import mirroir_mcp

final class VisionModelCacheIsolationIntegrationTests: XCTestCase {

    /// The `mirroir-mcp` binary SwiftPM built next to this test bundle.
    private var binary: URL {
        Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("mirroir-mcp")
    }

    func testTheBinaryMarksTheCacheFolderOfItsOwnBuild() throws {
        let binaryPath = binary.path
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: binaryPath), "build mirroir-mcp first: \(binaryPath)")
        let buildID = try XCTUnwrap(Self.uuid(ofBinaryAt: binaryPath), "no LC_UUID in \(binaryPath)")
        let name = VisionModelCacheIsolation.cacheName(executableName: "mirroir-mcp", buildID: buildID)
        let caches = try XCTUnwrap(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
        let started = Date()

        XCTAssertEqual(try Self.run(binaryPath, ["--version"]), 0)

        let folder = caches.appendingPathComponent(name)
        let modified = try FileManager.default.attributesOfItem(atPath: folder.path)[.modificationDate] as? Date
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(modified).timeIntervalSince(started), -1,
                                    "\(name) was not marked by the run")
    }

    private static func run(_ path: String, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// The LC_UUID `dwarfdump --uuid` reports for the binary at `path`.
    private static func uuid(ofBinaryAt path: String) throws -> UUID? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/dwarfdump")
        process.arguments = ["--uuid", path]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let words = String(decoding: data, as: UTF8.self).split(separator: " ")
        guard let index = words.firstIndex(of: "UUID:"), words.indices.contains(index + 1) else { return nil }
        return UUID(uuidString: String(words[index + 1]))
    }
}
