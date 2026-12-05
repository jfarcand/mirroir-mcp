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
// ABOUTME: Tests the one option-value reader and seconds check every subcommand parser shares.
// ABOUTME: Pure argument parsing: no process, no file system.

import XCTest
@testable import mirroir_mcp

final class CLIArgumentsValueTests: XCTestCase {

    private func value(_ arguments: [String]) throws -> (String, Int) {
        var index = 0
        let value = try CLIArguments.value(after: arguments[0], in: arguments, at: &index)
        return (value, index)
    }

    private func assertMissing(_ arguments: [String], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try value(arguments), file: file, line: line) { error in
            XCTAssertEqual(error as? CLIArgumentError, .missingValue(flag: arguments[0]), file: file, line: line)
        }
    }

    func testTheValueAfterAnOptionIsReadAndTheIndexLandsOnIt() throws {
        let (read, index) = try value(["--out", "/tmp/x", "--watch"])
        XCTAssertEqual(read, "/tmp/x")
        XCTAssertEqual(index, 1)
    }

    func testAMissingEmptyOrOptionLikeValueIsMissing() {
        assertMissing(["--out"])
        assertMissing(["--out", ""])
        assertMissing(["--app", "--name"])
    }

    func testSecondsMustBeAPositiveWholeNumber() throws {
        XCTAssertEqual(try CLIArguments.positiveSeconds("30", flag: "--timeout"), 30)
        for raw in ["0", "-5", "1.5", "soon"] {
            XCTAssertThrowsError(try CLIArguments.positiveSeconds(raw, flag: "--timeout")) { error in
                XCTAssertEqual(error as? CLIArgumentError, .invalidValue(
                    flag: "--timeout", value: raw, expected: "a positive whole number of seconds"))
            }
        }
    }

    /// Every command reads its values the one way: record no longer takes the
    /// next option as a value, and the others no longer take an empty one.
    func testEveryCommandReadsValuesTheSameWay() {
        XCTAssertThrowsError(try RecordCommand.parseArguments(["--app", "--name", "Flow"])) { error in
            XCTAssertEqual(error as? CLIArgumentError, .missingValue(flag: "--app"))
        }
        XCTAssertThrowsError(try CompileCommand.parseArguments(["--timeout", ""])) { error in
            XCTAssertEqual(error as? CLIArgumentError, .missingValue(flag: "--timeout"))
        }
        XCTAssertThrowsError(try AXCaptureCommand.parseArguments(["--out", "", "name"])) { error in
            XCTAssertEqual(error as? CLIArgumentError, .missingValue(flag: "--out"))
        }
    }
}
