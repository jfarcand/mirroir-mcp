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
// ABOUTME: The terminal question of a pairing on a pseudo-terminal: typed-ahead input is discarded, and a silent terminal is no answer.
// ABOUTME: Also the cleaning of text from another machine before it is printed.

import Darwin
import Foundation
import XCTest
@testable import mirroir_mcp

final class TerminalPromptTests: XCTestCase {

    private var primary: Int32 = -1
    private var terminal: Int32 = -1

    override func setUpWithError() throws {
        guard openpty(&primary, &terminal, nil, nil, nil) == 0 else { throw CocoaError(.featureUnsupported) }
    }

    override func tearDown() {
        close(primary)
        close(terminal)
    }

    private func type(_ text: String) {
        let bytes = Array(text.utf8)
        _ = bytes.withUnsafeBufferPointer { write(primary, $0.baseAddress, $0.count) }
    }

    func testInputTypedBeforeThePromptIsDiscarded() {
        type("yes\n")
        // Long enough for the line to be in the terminal's input queue, where a flush finds it.
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertNil(TerminalPrompt.ask("Type yes: ", timeout: 0.5, input: terminal, output: terminal),
                     "a yes typed before the question answers nothing")
    }

    func testALineTypedAfterThePromptIsTheAnswer() {
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { [self] in type("  Yes \n") }
        XCTAssertEqual(TerminalPrompt.ask("Type yes: ", timeout: 10, input: terminal, output: terminal), "  Yes ")
        var buffer = [UInt8](repeating: 0, count: 256)
        let count = read(primary, &buffer, buffer.count)
        XCTAssertTrue(String(decoding: buffer[..<max(count, 0)], as: UTF8.self).hasPrefix("Type yes: "),
                      "the question is written to the terminal")
    }

    func testNoAnswerInTimeIsNil() {
        let started = Date()
        XCTAssertNil(TerminalPrompt.ask("Type yes: ", timeout: 0.4, input: terminal, output: terminal))
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertGreaterThanOrEqual(elapsed, 0.35)
        XCTAssertLessThan(elapsed, 3)
    }

    func testTheEndOfInputIsAnEmptyAnswer() {
        var ends: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&ends), 0)
        close(ends[1])
        defer { close(ends[0]) }
        XCTAssertEqual(TerminalPrompt.ask("Type yes: ", timeout: 5, input: ends[0], output: terminal), "")
    }

    func testTextFromAnotherMachineIsMadePrintable() {
        XCTAssertEqual(TerminalText.clean("octo\u{1b}[2Jcat\r\nnext\u{202E}txt\u{2028}x\u{0}", max: 128), "octo[2Jcatnexttxtx")
        XCTAssertEqual(TerminalText.clean("Zoé 太郎 <a@b.example>", max: 128), "Zoé 太郎 <a@b.example>")
        XCTAssertEqual(TerminalText.clean(String(repeating: "é", count: 300), max: 128).count, 128)
        XCTAssertEqual(TerminalText.clean("\u{7}\u{9b}\u{200B}", max: 128), "")
    }
}
