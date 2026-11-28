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
// ABOUTME: Tests how scroll_to_top finds the status-bar clock (carnet#118): a second read, then the strip enlarged.
// ABOUTME: Every source is OCR of the phone's picture; with no clock in any of them nothing is tapped.

import CoreGraphics
import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class ClockSearchTests: XCTestCase {

    private let clock = TapPoint(text: "09:07 1", tapX: 62, tapY: 61, confidence: 0.9)
    private let body = TapPoint(text: "Aujourd'hui", tapX: 63, tapY: 644, confidence: 0.9)

    private func screen(_ elements: [TapPoint]) -> ScreenDescriber.DescribeResult {
        ScreenDescriber.DescribeResult(elements: elements, screenshotBase64: "")
    }

    private func search(reads: [ScreenDescriber.DescribeResult?],
                        enlarged: (() -> [TapPoint]?)? = nil) -> (ScrollToTop.ClockSearch, Int) {
        var count = 0
        let result = ScrollToTop.findClock(
            windowHeight: 701, statusBarZone: 0.1,
            read: {
                defer { count += 1 }
                return count < reads.count ? reads[count] : reads.last ?? nil
            },
            enlarged: enlarged)
        return (result, count)
    }

    func testTheFirstReadIsUsedWhenItShowsTheClock() {
        let (result, reads) = search(reads: [screen([body, clock])])
        XCTAssertEqual(result, .found(CGPoint(x: 62, y: 61), .screen))
        XCTAssertEqual(reads, 1)
    }

    func testAFirstReadTakenTooEarlyIsReadAgain() {
        let (result, reads) = search(reads: [screen([body]), screen([body, clock])])
        XCTAssertEqual(result, .found(CGPoint(x: 62, y: 61), .secondRead))
        XCTAssertEqual(reads, 2)
    }

    func testTheEnlargedStripIsReadWhenBothReadsMissTheClock() {
        var stripReads = 0
        let (result, _) = search(reads: [screen([body]), screen([body])],
                                 enlarged: { stripReads += 1; return [self.clock] })
        XCTAssertEqual(result, .found(CGPoint(x: 62, y: 61), .enlargedStatusBar))
        XCTAssertEqual(stripReads, 1)
    }

    func testTheStripIsNotReadWhenAScreenReadFoundTheClock() {
        var stripReads = 0
        _ = search(reads: [screen([clock])], enlarged: { stripReads += 1; return [] })
        XCTAssertEqual(stripReads, 0)
    }

    func testATimeTheStripReadsBelowTheStatusBarIsNotTheClock() {
        let lower = TapPoint(text: "19:55", tapX: 62, tapY: 90, confidence: 0.9)
        XCTAssertEqual(search(reads: [screen([body])], enlarged: { [lower] }).0, .noClock)
    }

    func testNoClockAnywhereIsNoClock() {
        XCTAssertEqual(search(reads: [screen([body])], enlarged: { [] }).0, .noClock)
        XCTAssertEqual(search(reads: [screen([body])]).0, .noClock)
    }

    func testAScreenThatCannotBeReadIsUnreadable() {
        XCTAssertEqual(search(reads: [nil], enlarged: { nil }).0, .unreadable)
        XCTAssertEqual(search(reads: [nil]).0, .unreadable)
    }

    // MARK: - The enlarged strip

    /// Records what it was given and answers with fixed lines.
    private final class RecordingRecognizer: TextRecognizing, @unchecked Sendable {
        var lines: [RawTextElement] = []
        var imageSize: CGSize?
        var windowSize: CGSize?
        func recognizeText(in image: CGImage, windowSize: CGSize, contentBounds: CGRect) throws -> [RawTextElement] {
            imageSize = CGSize(width: image.width, height: image.height)
            self.windowSize = windowSize
            return lines
        }
    }

    private func frame(width: Int, height: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    func testTheStripIsTheTopOfTheFrameEnlargedAndMapsBackToWindowPoints() throws {
        let recognizer = RecordingRecognizer()
        recognizer.lines = [RawTextElement(text: "09:07", tapX: 62, textTopY: 55, textBottomY: 67,
                                           bboxWidth: 30, confidence: 0.9)]
        let points = try StatusBarReader.read(
            image: frame(width: 636, height: 1402), windowSize: CGSize(width: 318, height: 701),
            zoneFraction: 0.1, scale: 3, recognizer: recognizer)
        // 10% of 1402 rows is 141 rows (rounded up), read at three times their size.
        XCTAssertEqual(recognizer.imageSize, CGSize(width: 1908, height: 423))
        // 141 rows at 2 px per point is 70.5 points of window.
        XCTAssertEqual(recognizer.windowSize, CGSize(width: 318, height: 70.5))
        // The middle of the text box, not a tap point moved up toward an icon.
        XCTAssertEqual(points, [TapPoint(text: "09:07", tapX: 62, tapY: 61, confidence: 0.9)])
    }

    func testAFailedRecognizerIsAFailedRead() {
        let recognizer = StubTextRecognizer()
        recognizer.failure = TextRecognitionError.visionRequestFailed(underlying: NSError(domain: "t", code: 1))
        XCTAssertThrowsError(try StatusBarReader.read(
            image: frame(width: 636, height: 1402), windowSize: CGSize(width: 318, height: 701),
            zoneFraction: 0.1, scale: 3, recognizer: recognizer))
    }

    // MARK: - The tool

    /// A still screen whose whole-screen reads never show the clock, while its strip does.
    private final class StripOnlyClock: ScreenDescribing, StatusBarReading, @unchecked Sendable {
        let strip: [TapPoint]?
        init(strip: [TapPoint]?) { self.strip = strip }
        func describe(settleTimeoutUs: UInt32?) -> ScreenDescriber.DescribeResult? {
            ScreenDescriber.DescribeResult(
                elements: [TapPoint(text: "Aujourd'hui", tapX: 63, tapY: 644, confidence: 0.9)],
                screenshotBase64: "")
        }
        func readStatusBarEnlarged(zoneFraction: Double, scale: Int) -> [TapPoint]? { strip }
    }

    private func callTool(screen: StripOnlyClock, input: StubInput) -> (text: String, isError: Bool) {
        let policy = PermissionPolicy(skipPermissions: true, config: nil)
        let server = MCPServer(policy: policy, transport: .stdio)
        let bridge = StubBridge()
        bridge.windowInfo = WindowInfo(windowID: 1, position: .zero, size: CGSize(width: 318, height: 701), pid: 1)
        let describer = StubDescriber()
        let registry = makeTestRegistry(bridge: bridge, input: input, describer: describer,
                                        ocrDescriber: describer, ocrOverride: screen)
        MirroirMCP.registerScrollToTopTool(server: server, registry: registry)
        let response = server.handleRequest(JSONRPCRequest(
            jsonrpc: "2.0", id: .number(1), method: "tools/call",
            params: .object(["name": .string("scroll_to_top"), "arguments": .object([:])])))
        guard case .object(let result)? = response?.result,
              case .array(let content)? = result["content"],
              case .object(let first)? = content.first,
              case .string(let text)? = first["text"] else { return ("", false) }
        if case .bool(let isError)? = result["isError"] { return (text, isError) }
        return (text, false)
    }

    func testTheToolTapsTheClockTheEnlargedStripReadAndSaysSo() {
        let input = StubInput()
        let reply = callTool(screen: StripOnlyClock(strip: [clock]), input: input)
        XCTAssertFalse(reply.isError, reply.text)
        XCTAssertTrue(reply.text.contains("read from the status bar enlarged"), reply.text)
        XCTAssertEqual(input.tapCalls.count, 2)
        XCTAssertEqual(input.tapCalls.first?.x, 62)
        XCTAssertEqual(input.tapCalls.first?.y, 61)
    }

    func testTheToolTapsNothingWhenTheStripShowsNoClockEither() {
        let input = StubInput()
        let reply = callTool(screen: StripOnlyClock(strip: []), input: input)
        XCTAssertTrue(reply.isError)
        XCTAssertTrue(reply.text.contains("Nothing was tapped"), reply.text)
        XCTAssertTrue(input.tapCalls.isEmpty)
    }
}
