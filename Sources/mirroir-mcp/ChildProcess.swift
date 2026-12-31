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
// ABOUTME: Runs a child program to completion: input written, both outputs drained, stopped past a deadline.
// ABOUTME: The child never shares the server's stdin or stdout, which carry the JSON-RPC stream on stdio.

import Foundation

/// One child program run to its end. Every stream is the child's own: stdin
/// is a pipe holding `input` (or nothing), stdout and stderr are pipes read
/// while it runs, so a chatty child cannot block on a full pipe and nothing it
/// prints can land between two JSON-RPC lines of a stdio server.
enum ChildProcess {

    /// How a run ended.
    enum Outcome: Equatable {
        /// The program ran and exited with `status`.
        case exited(status: Int32, stdout: Data, stderr: Data)
        /// The program outlived its deadline and was stopped.
        case timedOut
        /// The program could not be started.
        case cannotStart(String)
    }

    /// The executable and arguments that run `program` with `arguments`: an
    /// absolute path directly, a bare name through `/usr/bin/env` and `PATH`.
    static func invocation(of program: String, arguments: [String]) -> (URL, [String]) {
        if program.hasPrefix("/") {
            return (URL(fileURLWithPath: program), arguments)
        }
        return (URL(fileURLWithPath: "/usr/bin/env"), [program] + arguments)
    }

    /// Run `executable` with `arguments`, write `input` to its stdin, and wait
    /// up to `timeoutSeconds` (at least one) for it to exit. `environment`
    /// replaces the inherited one when given. The run's pipes are closed when it
    /// returns, on any thread: they are autoreleased, and it drains its own pool.
    static func run(executable: URL, arguments: [String], input: Data = Data(),
                    environment: [String: String]? = nil, timeoutSeconds: Int) -> Outcome {
        autoreleasepool {
            runInPool(executable: executable, arguments: arguments, input: input,
                      environment: environment, timeoutSeconds: timeoutSeconds)
        }
    }

    private static func runInPool(executable: URL, arguments: [String], input: Data,
                                  environment: [String: String]?, timeoutSeconds: Int) -> Outcome {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        // Set before launch: a program that exits at once must still signal.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            return .cannotStart(error.localizedDescription)
        }

        // Drain both pipes while the program runs, so a chatty one cannot block on a full pipe.
        let output = PipeCollector(stdoutPipe.fileHandleForReading)
        let errors = PipeCollector(stderrPipe.fileHandleForReading)
        // Written off this thread: a program that never reads its stdin must not
        // block the caller past the deadline on a full pipe. A program that exits
        // without reading closes the pipe; the write then fails with EPIPE (the
        // handle raises no SIGPIPE) and the exit status decides.
        let writer = stdinPipe.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        DispatchQueue.global().async {
            try? writer.write(contentsOf: input)
            try? writer.close()
        }

        if exited.wait(timeout: .now() + .seconds(max(1, timeoutSeconds))) == .timedOut {
            process.terminate()
            return .timedOut
        }
        return .exited(status: process.terminationStatus, stdout: output.finish(), stderr: errors.finish())
    }
}

/// Reads a pipe to its end on a background queue.
private final class PipeCollector: @unchecked Sendable {
    private var data = Data()
    private let done = DispatchSemaphore(value: 0)

    init(_ handle: FileHandle) {
        DispatchQueue.global().async { [self] in
            data = handle.readDataToEndOfFile()
            done.signal()
        }
    }

    /// The pipe's whole content, once its writer has closed it.
    func finish() -> Data {
        done.wait()
        return data
    }
}
