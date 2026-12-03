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
// ABOUTME: Tests for the atomic 0600 replace of a private state file: mode, atomic swap, directory rules, cleanup.
// ABOUTME: Every case runs in a temporary directory; no real state file is read or written.

import XCTest
@testable import mirroir_mcp

final class PrivateFileReplaceTests: XCTestCase {

    private var directory = ""

    override func setUpWithError() throws {
        directory = NSTemporaryDirectory() + "private-file-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)
        try FileManager.default.removeItem(atPath: directory)
    }

    private func mode(_ path: String) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
    }

    func testANewFileIsWrittenMode600InAMode700Directory() throws {
        let path = directory + "/oauth/grants.json"
        try PrivateFile.replace(path: path, data: Data("{}".utf8))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), Data("{}".utf8))
        XCTAssertEqual(try mode(path), 0o600)
        XCTAssertEqual(try mode(directory + "/oauth"), 0o700)
    }

    func testAnExistingFileIsReplacedByANewInode() throws {
        let path = directory + "/state.json"
        try PrivateFile.replace(path: path, data: Data("old".utf8))
        let before = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.systemFileNumber] as? Int)
        let reader = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? reader.close() }

        try PrivateFile.replace(path: path, data: Data("new".utf8))
        let after = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.systemFileNumber] as? Int)
        XCTAssertNotEqual(before, after, "renamed over, never rewritten in place")
        XCTAssertEqual(try reader.readToEnd(), Data("old".utf8), "an open reader keeps the whole old contents")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), Data("new".utf8))
        XCTAssertEqual(try mode(path), 0o600)
    }

    func testAFileLeftReadableByOthersBecomesPrivateWhenReplaced() throws {
        let path = directory + "/state.json"
        try Data("old".utf8).write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        try PrivateFile.replace(path: path, data: Data("new".utf8))
        XCTAssertEqual(try mode(path), 0o600)
    }

    func testNoTemporaryFileIsLeftBehind() throws {
        let path = directory + "/state.json"
        try PrivateFile.replace(path: path, data: Data("a".utf8))
        try PrivateFile.replace(path: path, data: Data("b".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory), ["state.json"])
    }

    func testAStaleTemporaryFileFromThisPidIsReplaced() throws {
        let path = directory + "/state.json"
        let stale = "\(path).\(getpid()).tmp"
        try Data("stale".utf8).write(to: URL(fileURLWithPath: stale))
        try PrivateFile.replace(path: path, data: Data("fresh".utf8))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), Data("fresh".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale))
    }

    func testADirectoryOthersCanWriteIsRefused() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: directory)
        let path = directory + "/state.json"
        XCTAssertThrowsError(try PrivateFile.replace(path: path, data: Data("x".utf8))) {
            XCTAssertEqual($0 as? PrivateFile.LoadError, .directoryTooOpen(directory, mode: 0o777))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testAReplacedFilePassesLoad() throws {
        let path = directory + "/secret"
        try PrivateFile.replace(path: path, data: Data("0123456789abcdef\n".utf8))
        XCTAssertEqual(try PrivateFile.load(path: path, minimumLength: 16), "0123456789abcdef")
    }
}
