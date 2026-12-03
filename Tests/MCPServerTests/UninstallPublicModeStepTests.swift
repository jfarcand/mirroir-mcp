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
// ABOUTME: Runs the public-mode step of uninstall-mirroir.sh against a throwaway home: the OAuth state goes,
// ABOUTME: the owner's certificate directory stays and is named.

import Foundation
import XCTest

final class UninstallPublicModeStepTests: XCTestCase {

    private static let scriptURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("uninstall-mirroir.sh")

    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("uninstall-public-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    /// The step 5 block of the uninstaller.
    private func publicModeStep() throws -> String {
        let script = try String(contentsOf: Self.scriptURL, encoding: .utf8)
        let start = try XCTUnwrap(script.range(of: "# --- Step 5:"), "uninstaller has no step 5")
        let end = try XCTUnwrap(script.range(of: "# --- Step 6:", range: start.upperBound..<script.endIndex))
        return String(script[start.lowerBound..<end.lowerBound])
    }

    private func run() throws -> (status: Int32, output: String) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", try publicModeStep()]
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, output)
    }

    func testTheOAuthStateIsRemovedAndTheCertificatesAreKept() throws {
        let oauth = home.appendingPathComponent(".mirroir-mcp/oauth")
        let tls = home.appendingPathComponent(".mirroir-mcp/tls")
        for directory in [oauth, tls] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data("{}".utf8).write(to: oauth.appendingPathComponent("grants.json"))
        try Data("key".utf8).write(to: tls.appendingPathComponent("privkey.pem"))

        let (status, output) = try run()
        XCTAssertEqual(status, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oauth.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: tls.appendingPathComponent("privkey.pem").path))
        XCTAssertTrue(output.contains("Removed \(oauth.path)"), output)
        XCTAssertTrue(output.contains("Kept \(tls.path)"), output)
    }

    func testNothingToRemoveIsFine() throws {
        let (status, output) = try run()
        XCTAssertEqual(status, 0)
        XCTAssertFalse(output.contains("Removed"), output)
        XCTAssertFalse(output.contains("Kept"), output)
    }
}
