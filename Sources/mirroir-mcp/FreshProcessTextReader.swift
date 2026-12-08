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
// ABOUTME: Reads the text in an image by running this binary's `recognize-text` command in a new process.
// ABOUTME: The way out for a process whose own Vision read failed, is slow, or is held behind one that is.

import CoreGraphics
import Foundation
import HelperLib
import ImageIO
import UniformTypeIdentifiers

/// Why a fresh-process read produced no lines.
enum FreshProcessReadError: Error, CustomStringConvertible, Equatable {
    /// This process was not started from the mirroir entry point (a test host).
    case noExecutable
    /// The image could not be written for the child to read.
    case imageNotWritten
    /// The child could not be started.
    case launchFailed(String)
    /// The child ran longer than it may (`FreshProcessTextReader.timeout(for:)`).
    case timedOut(seconds: Int)
    /// The child exited with a non-zero status; `message` is its stderr tail.
    case childFailed(status: Int32, message: String)
    /// The child's output was not the JSON `recognize-text` prints.
    case unreadableOutput

    var description: String {
        switch self {
        case .noExecutable: return "no mirroir executable to run"
        case .imageNotWritten: return "the image could not be written for the child process"
        case .launchFailed(let reason): return "the child process could not start: \(reason)"
        case .timedOut(let seconds): return "the child process took longer than \(seconds) s"
        case .childFailed(let status, let message): return "the child process exited \(status): \(message)"
        case .unreadableOutput: return "the child process printed no readable lines"
        }
    }
}

/// Runs `<this binary> recognize-text --level <level> <png>` and decodes the lines it prints.
enum FreshProcessTextReader {

    /// The binary to run, set by the entry point. Nil in a test host, where the
    /// running executable is not mirroir and must never be launched.
    nonisolated(unsafe) static var executablePath: String?

    /// How long a child reading at `level` may take. An accurate child whose
    /// Vision model is not yet in the cache compiles it first.
    static func timeout(for level: OCRLevel) -> TimeInterval {
        switch level {
        case .fast: return TimingConstants.ocrFastChildTimeoutSeconds
        case .accurate: return TimingConstants.ocrAccurateCompileTimeoutSeconds
        }
    }

    /// The child's command line for reading the image at `path` at `level`.
    static func arguments(imagePath path: String, level: OCRLevel) -> [String] {
        [RecognizeTextCommand.commandName, RecognizeTextCommand.levelOption, level.rawValue, path]
    }

    /// Read `image` in a new process at `level`.
    ///
    /// - Throws: `FreshProcessReadError` when there is no binary to run, the
    ///   child fails or times out, or its output cannot be decoded.
    static func read(_ image: CGImage, level: OCRLevel) throws -> [RecognizedTextLine] {
        guard let executablePath else { throw FreshProcessReadError.noExecutable }
        let imageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mirroir-ocr-\(UUID().uuidString).png")
        guard writePNG(image, to: imageURL) else { throw FreshProcessReadError.imageNotWritten }
        defer { try? FileManager.default.removeItem(at: imageURL) }

        // The child captures nothing, so it needs no executable copy of its own.
        var environment = ProcessInfo.processInfo.environment
        environment[ExecutablePathIsolation.isolatedEnvironmentKey] = "1"
        let started = DispatchTime.now()
        let timeoutSeconds = Int(timeout(for: level))
        let outcome = ChildProcess.run(executable: URL(fileURLWithPath: executablePath),
                                       arguments: arguments(imagePath: imageURL.path, level: level),
                                       environment: environment, timeoutSeconds: timeoutSeconds)
        let elapsedMs = (DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
        let stdout: Data
        switch outcome {
        case .cannotStart(let reason):
            throw FreshProcessReadError.launchFailed(reason)
        case .timedOut:
            throw FreshProcessReadError.timedOut(seconds: timeoutSeconds)
        case .exited(let status, let output, let errors):
            guard status == 0 else {
                throw FreshProcessReadError.childFailed(
                    status: status, message: String(String(decoding: errors, as: UTF8.self).suffix(300)))
            }
            stdout = output
        }
        guard let lines = try? JSONDecoder().decode([RecognizedTextLine].self, from: stdout) else {
            throw FreshProcessReadError.unreadableOutput
        }
        DebugLog.persist("OCR", "fresh-process \(level.rawValue) read: \(lines.count) lines in \(elapsedMs)ms")
        return lines
    }

    /// Write `image` as a PNG at `url`; false when ImageIO refuses.
    static func writePNG(_ image: CGImage, to url: URL) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }
}
