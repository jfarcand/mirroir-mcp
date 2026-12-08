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
// ABOUTME: Runs the built binary's `recognize-text --level fast` on a rendered probe and decodes the lines it prints.
// ABOUTME: GitHub #103: a slow or stuck in-process read is replaced by exactly this child at the fast level.

import Foundation
import XCTest
@testable import mirroir_mcp

final class RecognizeTextLevelIntegrationTests: XCTestCase {

    /// The `mirroir-mcp` binary SwiftPM built next to this test bundle.
    private var binary: URL {
        Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("mirroir-mcp")
    }

    func testAFastChildReadsTheProbe() throws {
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: binary.path), "build mirroir-mcp first: \(binary.path)")
        let probe = try XCTUnwrap(TextRecognitionSelfTest.renderProbeImage())
        let png = FileManager.default.temporaryDirectory.appendingPathComponent("mirroir-level-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: png) }
        XCTAssertTrue(FreshProcessTextReader.writePNG(probe, to: png))

        let outcome = ChildProcess.run(
            executable: binary,
            arguments: FreshProcessTextReader.arguments(imagePath: png.path, level: .fast),
            environment: ProcessInfo.processInfo.environment,
            timeoutSeconds: Int(FreshProcessTextReader.timeout(for: .fast)))
        guard case .exited(let status, let output, let errors) = outcome else {
            return XCTFail("the fast child did not finish: \(outcome)")
        }
        XCTAssertEqual(status, 0, String(decoding: errors, as: UTF8.self))
        let lines = try JSONDecoder().decode([RecognizedTextLine].self, from: output)
        XCTAssertTrue(lines.contains { $0.text.uppercased().contains(TextRecognitionSelfTest.probeText) },
                      "read: \(lines.map(\.text))")
    }

    func testAnUnknownLevelIsRefused() throws {
        let outcome = ChildProcess.run(executable: binary, arguments: ["recognize-text", "--level", "quick", "x.png"],
                                       environment: ProcessInfo.processInfo.environment, timeoutSeconds: 30)
        guard case .exited(let status, _, let errors) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(status, CLIDispatch.usageExitCode)
        XCTAssertTrue(String(decoding: errors, as: UTF8.self).contains("quick"))
    }
}
