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
// ABOUTME: Asks one question in a terminal and waits a bounded time for one line: what was typed before the question is thrown away.
// ABOUTME: A Return pressed during a long wait can therefore never answer a question the person has not read yet.

import Darwin
import Foundation

/// A question asked on a terminal.
enum TerminalPrompt {

    private static let readSize = 1_024
    private static let newline = UInt8(ascii: "\n")
    private static let millisecondsPerSecond = 1_000.0

    /// Discard the input typed so far, write `prompt` to `output`, and read one line from
    /// `input`.
    ///
    /// - Returns: The line without its line break; empty at the end of input; nil when no
    ///   line came within `timeout` seconds.
    static func ask(_ prompt: String, timeout: TimeInterval, input: Int32 = STDIN_FILENO,
                    output: Int32 = STDOUT_FILENO) -> String? {
        tcflush(input, TCIFLUSH)
        let text = Array(prompt.utf8)
        _ = text.withUnsafeBufferPointer { write(output, $0.baseAddress, $0.count) }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var line: [UInt8] = []
        while true {
            let left = deadline - ProcessInfo.processInfo.systemUptime
            guard left > 0 else { return nil }
            var descriptor = pollfd(fd: input, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, Int32(min(left * millisecondsPerSecond, Double(Int32.max))))
            if ready < 0, errno == EINTR { continue }
            guard ready > 0 else { return nil }
            var buffer = [UInt8](repeating: 0, count: readSize)
            let count = read(input, &buffer, readSize)
            guard count > 0 else { return String(decoding: line, as: UTF8.self) }
            if let end = buffer[..<count].firstIndex(of: newline) {
                line.append(contentsOf: buffer[..<end])
                return String(decoding: line, as: UTF8.self)
            }
            line.append(contentsOf: buffer[..<count])
        }
    }
}
