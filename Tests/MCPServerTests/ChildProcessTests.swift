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
// ABOUTME: Tests ChildProcess against real programs: input, large outputs, a child that never reads, a deadline.
// ABOUTME: Each run uses /bin/sh, so the cases are the shapes a scene decider or an AI agent command can take.

import XCTest
@testable import mirroir_mcp

final class ChildProcessTests: XCTestCase {

    private func shell(_ script: String, input: Data = Data(), timeout: Int = 10) -> ChildProcess.Outcome {
        ChildProcess.run(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
                         input: input, timeoutSeconds: timeout)
    }

    func testInputReachesTheProgramAndItsOutputComesBack() {
        XCTAssertEqual(shell("cat", input: Data("hello".utf8)),
                       .exited(status: 0, stdout: Data("hello".utf8), stderr: Data()))
    }

    func testOutputsLargerThanAPipeBufferDoNotBlock() {
        guard case .exited(let status, let stdout, let stderr) = shell(
            "head -c 300000 /dev/zero; head -c 300000 /dev/zero 1>&2") else { return XCTFail("exited") }
        XCTAssertEqual(status, 0)
        XCTAssertEqual(stdout.count, 300_000)
        XCTAssertEqual(stderr.count, 300_000)
    }

    func testAProgramThatNeverReadsItsInputStillFinishes() {
        let input = Data(repeating: 0x41, count: 1_000_000)
        guard case .exited(let status, _, _) = shell("exit 3", input: input) else { return XCTFail("exited") }
        XCTAssertEqual(status, 3, "its exit status decides, and the caller is not killed by the dead pipe")
    }

    func testAProgramPastItsDeadlineIsStopped() {
        let started = Date()
        XCTAssertEqual(shell("sleep 30", timeout: 1), .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    func testAMissingProgramCannotStart() {
        guard case .cannotStart = ChildProcess.run(executable: URL(fileURLWithPath: "/nonexistent/program"),
                                                   arguments: [], timeoutSeconds: 1) else {
            return XCTFail("a missing executable is reported, not run")
        }
    }

    func testABareNameRunsThroughEnv() {
        let (url, arguments) = ChildProcess.invocation(of: "claude", arguments: ["-p"])
        XCTAssertEqual(url.path, "/usr/bin/env")
        XCTAssertEqual(arguments, ["claude", "-p"])
        XCTAssertEqual(ChildProcess.invocation(of: "/bin/echo", arguments: ["x"]).1, ["x"])
    }

    /// The files this process has open.
    private var openFiles: Int {
        get throws { try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count }
    }

    func testRunsLeaveNoPipeOpenOnAThreadThatDrainsNoPool() throws {
        let runs = 40
        let before = try openFiles
        let finished = expectation(description: "runs finished")
        let thread = Thread {
            for _ in 0..<runs { _ = self.shell("exit 0") }
            // Counted by the test while this thread still holds whatever its runs autoreleased.
            finished.fulfill()
            Thread.sleep(forTimeInterval: 2)
        }
        thread.start()
        wait(for: [finished], timeout: 30)
        XCTAssertLessThan(try openFiles, before + runs, "each run closes its pipes when it returns")
    }
}
