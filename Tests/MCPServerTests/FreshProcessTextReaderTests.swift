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
// ABOUTME: Tests the fresh-process OCR recovery: the fallback order and level, the child's JSON, and its command line.
// ABOUTME: The readers are closures here; the real stuck-process recovery is measured on a device (carnet#90).

import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import mirroir_mcp

final class FreshProcessTextReaderTests: XCTestCase {

    private struct Stuck: Error, Equatable {}
    private struct ChildFailed: Error {}

    private let line = RecognizedTextLine(text: "Calendar", boundingBox: CGRect(x: 0.1, y: 0.8, width: 0.2, height: 0.03),
                                          confidence: 1)

    private func image() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try XCTUnwrap(context.makeImage())
    }

    // MARK: - Fallback order

    private func read(_ outcome: VisionReadGate.Outcome<[RecognizedTextLine]>, level: OCRLevel = .accurate,
                      fastLevelMisses: [String]? = [],
                      report: VisionReadReport = VisionReadReport(),
                      fresh: @escaping (OCRLevel) throws -> [RecognizedTextLine]) throws -> [RecognizedTextLine] {
        try AppleVisionTextRecognizer.read(
            try image(), level: level, outcome: outcome, fastLevelMisses: fastLevelMisses,
            freshProcess: { _, level in try fresh(level) }, report: report)
    }

    func testAWorkingProcessNeverStartsAChild() throws {
        let report = VisionReadReport()
        let lines = try read(.finished(.success([line])), report: report) { _ in
            XCTFail("no child when the process reads"); return []
        }
        XCTAssertEqual(lines, [line])
        XCTAssertEqual(report.latest?.level, .accurate)
        XCTAssertNil(report.latest?.fallback)
    }

    /// carnet#90: a process whose Vision model left the cache fails every read;
    /// a fresh process reads the same frame, at the fast level, which compiles no model.
    func testAFailingProcessReadsThroughAFreshOneAtFast() throws {
        let report = VisionReadReport()
        var asked: [OCRLevel] = []
        let lines = try read(.finished(.failure(Stuck())), report: report) { asked.append($0); return [self.line] }
        XCTAssertEqual(lines, [line])
        XCTAssertEqual(asked, [.fast])
        XCTAssertEqual(report.latest?.level, .fast)
        XCTAssertTrue(try XCTUnwrap(report.latest?.fallback).contains("failed"))
    }

    /// GitHub #103: a read parked on Vision's compiler is waited for no longer
    /// than the bound; the frame is read in a fresh process at the fast level.
    func testASlowReadIsReplacedByAFastFreshOne() throws {
        let report = VisionReadReport()
        var asked: [OCRLevel] = []
        let lines = try read(.timedOut(seconds: 15), report: report) { asked.append($0); return [self.line] }
        XCTAssertEqual(lines, [line])
        XCTAssertEqual(asked, [.fast])
        XCTAssertEqual(report.latest?.fallback, "the accurate read took longer than 15 s")
    }

    func testAReadBehindARunningOneGoesStraightToAFreshProcess() throws {
        let report = VisionReadReport()
        _ = try read(.busy(runningFor: 42), report: report) { _ in [self.line] }
        XCTAssertEqual(report.latest?.fallback, "an earlier accurate read has been running for 42 s")
    }

    /// The fast level reads six Latin-script languages; a request it reads
    /// none of stays at accurate, and one it reads only partly says which it drops.
    func testTheFreshLevelFollowsTheLanguagesFastReads() throws {
        var asked: [OCRLevel] = []
        _ = try read(.timedOut(seconds: 15), fastLevelMisses: nil) { asked.append($0); return [] }
        XCTAssertEqual(asked, [.accurate])

        let report = VisionReadReport()
        _ = try read(.timedOut(seconds: 15), fastLevelMisses: ["ko-KR"], report: report) { _ in [] }
        XCTAssertEqual(report.latest?.fallback,
                       "the accurate read took longer than 15 s; the fast level does not read ko-KR")
    }

    func testAFastConfigurationStaysFast() throws {
        var asked: [OCRLevel] = []
        _ = try read(.timedOut(seconds: 15), level: .fast, fastLevelMisses: nil) { asked.append($0); return [] }
        XCTAssertEqual(asked, [.fast])
    }

    func testWhenBothFailTheInProcessErrorIsReported() throws {
        XCTAssertThrowsError(try read(.finished(.failure(Stuck()))) { _ in throw ChildFailed() }) {
            XCTAssertEqual($0 as? Stuck, Stuck())
        }
        XCTAssertThrowsError(try read(.timedOut(seconds: 15)) { _ in throw ChildFailed() }) {
            XCTAssertTrue(String(describing: $0).contains("did not answer: the accurate read took longer than 15 s"))
        }
    }

    func testFastMissesNameTheLanguagesFastCannotRead() {
        let fast = ["en-US", "fr-FR", "it-IT", "de-DE", "es-ES", "pt-BR"]
        XCTAssertEqual(AppleVisionTextRecognizer.fastLevelMisses(requested: ["fr-CA", "en-US"], fastSupported: fast), [])
        XCTAssertEqual(AppleVisionTextRecognizer.fastLevelMisses(requested: ["ko-KR", "en-US"], fastSupported: fast),
                       ["ko-KR"])
        XCTAssertNil(AppleVisionTextRecognizer.fastLevelMisses(requested: ["ko-KR", "ja-JP"], fastSupported: fast))
    }

    // MARK: - The child

    func testATestHostNeverLaunchesItself() throws {
        XCTAssertNil(FreshProcessTextReader.executablePath, "only the mirroir entry point sets it")
        XCTAssertThrowsError(try FreshProcessTextReader.read(try image(), level: .fast)) {
            XCTAssertEqual($0 as? FreshProcessReadError, .noExecutable)
        }
    }

    func testLinesSurviveTheTripThroughJSON() throws {
        let data = try JSONEncoder().encode([line])
        XCTAssertEqual(try JSONDecoder().decode([RecognizedTextLine].self, from: data), [line])
    }

    func testTheFrameIsWrittenAsAReadablePNG() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mirroir-ocr-test-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(FreshProcessTextReader.writePNG(try image(), to: url))
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width, 4)
    }

    // MARK: - Command line

    func testTheCommandTakesOneImagePathAndALevel() throws {
        XCTAssertEqual(try RecognizeTextCommand.parseArguments(["/tmp/frame.png"]),
                       .init(imagePath: "/tmp/frame.png", level: nil))
        XCTAssertEqual(try RecognizeTextCommand.parseArguments(["--level", "fast", "/tmp/frame.png"]),
                       .init(imagePath: "/tmp/frame.png", level: .fast))
        XCTAssertThrowsError(try RecognizeTextCommand.parseArguments([]))
        XCTAssertThrowsError(try RecognizeTextCommand.parseArguments(["--fast"]))
        XCTAssertThrowsError(try RecognizeTextCommand.parseArguments(["--level"]))
        XCTAssertThrowsError(try RecognizeTextCommand.parseArguments(["--level", "quick", "a.png"]))
        XCTAssertThrowsError(try RecognizeTextCommand.parseArguments(["--level", "fast"]))
        XCTAssertThrowsError(try RecognizeTextCommand.parseArguments(["a.png", "b.png"]))
    }

    func testTheChildIsToldItsLevelAndBoundedByIt() {
        XCTAssertEqual(FreshProcessTextReader.arguments(imagePath: "/tmp/f.png", level: .fast),
                       ["recognize-text", "--level", "fast", "/tmp/f.png"])
        XCTAssertLessThan(FreshProcessTextReader.timeout(for: .fast), FreshProcessTextReader.timeout(for: .accurate))
        XCTAssertEqual(FreshProcessReadError.timedOut(seconds: 30).description,
                       "the child process took longer than 30 s")
    }

    func testTheCommandIsRouted() {
        guard case .subcommand(let command, let arguments) = CLIDispatch.route(["recognize-text", "frame.png"]) else {
            return XCTFail("recognize-text is a subcommand")
        }
        XCTAssertEqual(command.name, RecognizeTextCommand.commandName)
        XCTAssertEqual(arguments, ["frame.png"])
    }
}
