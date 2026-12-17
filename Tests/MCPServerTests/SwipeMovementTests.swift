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
// ABOUTME: Tests that swipe tells a screen that moved from one that did not (carnet#116).
// ABOUTME: A still swipe is sent once more; a second still one is reported; with expect, expect decides.

import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import HelperLib
@testable import mirroir_mcp

/// A list of horizontal stripes, `offset` rows scrolled, as a PNG.
func stripedListPNG(offset: Int, width: Int = 100, height: Int = 200, mark: (x: Int, y: Int)? = nil) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for row in 0 ..< height {
        let shade: CGFloat = ((row + offset) / 10) % 2 == 0 ? 0.1 : 0.9
        context.setFillColor(CGColor(red: shade, green: shade, blue: shade, alpha: 1))
        context.fill(CGRect(x: 0, y: row, width: width, height: 1))
    }
    if let mark {
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: mark.x, y: mark.y, width: 1, height: 1))
    }
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}

/// A read of a list scrolled `offset` rows: rows of text 60 pt apart, and the
/// picture scrolled with them. `frameSeed` changes the picture alone (an
/// animated card under still text).
func listRead(offset: Int, frameSeed: Int = 0, text: Bool = true) -> ScreenDescriber.DescribeResult {
    let rows = text ? (0 ..< 6).map { index in
        TapPoint(text: "Row \(index + offset / 15)", tapX: 50, tapY: Double(40 + 25 * index), confidence: 0.95)
    } : []
    let png = stripedListPNG(offset: offset + frameSeed * 7)
    return ScreenDescriber.DescribeResult(elements: rows, screenshotBase64: png.base64EncodedString())
}

final class SwipeMovementJudgeTests: XCTestCase {

    private let band = 0.1 ... 0.9

    func testTheSamePictureIsStill() {
        XCTAssertEqual(SwipeMovement.judge(before: stripedListPNG(offset: 0), after: stripedListPNG(offset: 0), band: band), .still)
    }

    func testAFewChangedPixelsAreStill() {
        let after = stripedListPNG(offset: 0, mark: (x: 50, y: 100))
        XCTAssertEqual(SwipeMovement.judge(before: stripedListPNG(offset: 0), after: after, band: band), .still)
    }

    func testScrolledContentMoved() {
        XCTAssertEqual(SwipeMovement.judge(before: stripedListPNG(offset: 0), after: stripedListPNG(offset: 15), band: band), .moved)
    }

    func testStillTextOverAnAnimatedPictureIsStill() {
        XCTAssertEqual(SwipeMovement.judge(before: listRead(offset: 0), after: listRead(offset: 0, frameSeed: 3),
                                           band: band, windowHeight: 200), .still)
    }

    func testTextThatMovedIsMovement() {
        XCTAssertEqual(SwipeMovement.judge(before: listRead(offset: 0), after: listRead(offset: 45),
                                           band: band, windowHeight: 200), .moved)
    }

    /// Measured on an App Store card: its artwork reads as symbols and
    /// letters that differ from one read to the next, and in a narrow row band
    /// they are a large part of the text. The card's real text stayed put.
    func testArtworkNoiseInOneReadIsNotMovement() {
        let still = [TapPoint(text: "De l'Inde au Canada", tapX: 150, tapY: 100, confidence: 0.95),
                     TapPoint(text: "JioHotstar", tapX: 80, tapY: 120, confidence: 0.95)]
        let before = ScreenDescriber.DescribeResult(
            elements: still + [TapPoint(text: "|¥AFI'j", tapX: 200, tapY: 110, confidence: 0.3)], screenshotBase64: "")
        let after = ScreenDescriber.DescribeResult(
            elements: still + [TapPoint(text: "nKx", tapX: 60, tapY: 105, confidence: 0.3),
                               TapPoint(text: "W8", tapX: 210, tapY: 112, confidence: 0.3)], screenshotBase64: "")
        XCTAssertEqual(SwipeMovement.judge(before: before, after: after, band: band, windowHeight: 200), .still)
    }

    func testTextOnlyOneReadHasIsMovement() {
        let before = ScreenDescriber.DescribeResult(
            elements: [TapPoint(text: "Card 1", tapX: 50, tapY: 100, confidence: 0.95)], screenshotBase64: "")
        let after = ScreenDescriber.DescribeResult(elements: [], screenshotBase64: "")
        XCTAssertEqual(SwipeMovement.judge(before: before, after: after, band: band, windowHeight: 200), .moved)
    }

    func testWithNoTextThePictureDecides() {
        XCTAssertEqual(SwipeMovement.judge(before: listRead(offset: 0, text: false),
                                           after: listRead(offset: 0, frameSeed: 3, text: false),
                                           band: band, windowHeight: 200), .moved)
        XCTAssertEqual(SwipeMovement.judge(before: listRead(offset: 0, text: false),
                                           after: listRead(offset: 0, text: false),
                                           band: band, windowHeight: 200), .still)
    }

    func testFramesThatCannotBeComparedDecideNothing() {
        XCTAssertEqual(SwipeMovement.judge(before: nil, after: stripedListPNG(offset: 0), band: band), .unknown)
        XCTAssertEqual(SwipeMovement.judge(before: Data([1, 2, 3]), after: stripedListPNG(offset: 0), band: band), .unknown)
        XCTAssertEqual(SwipeMovement.judge(before: stripedListPNG(offset: 0, width: 50),
                                           after: stripedListPNG(offset: 0), band: band), .unknown)
    }
}

/// A screen whose list scrolls 3 rows for each swipe `moves` lets through,
/// and whose picture also changes on every read when `animated`.
final class ScrollingScreen: ScreenDescribing, @unchecked Sendable {
    let moves: (Int) -> Bool
    let animated: Bool
    /// When set, the list stays put and only a carousel row at y 100 moves
    /// sideways, 30 pt for each swipe `moves` lets through.
    let carousel: Bool
    var count: () -> Int = { 0 }
    private var reads = 0
    init(animated: Bool = false, carousel: Bool = false, moves: @escaping (Int) -> Bool) {
        self.moves = moves
        self.animated = animated
        self.carousel = carousel
    }
    func describe(settleTimeoutUs: UInt32?) -> ScreenDescriber.DescribeResult? {
        reads += 1
        let moved = (0 ..< count()).filter { moves($0 + 1) }.count
        guard carousel else { return listRead(offset: moved * 45, frameSeed: animated ? reads : 0) }
        let still = listRead(offset: 0)
        let cards = (0 ..< 3).map { index in
            TapPoint(text: "Card \(index)", tapX: Double(20 + 30 * index - 30 * moved), tapY: 100, confidence: 0.95)
        }
        return ScreenDescriber.DescribeResult(elements: still.elements + cards, screenshotBase64: still.screenshotBase64)
    }
}

final class SwipeFlickDurationTests: XCTestCase {
    func testTheFlickDurationIsTheLongestStillAtFlickSpeed() {
        XCTAssertEqual(SwipeGestureProfile.flickDurationMs(distance: 320), 160)
        XCTAssertEqual(SwipeGestureProfile.flickDurationMs(distance: 1), 1)
        XCTAssertEqual(SwipeGestureProfile.flickDurationMs(distance: 0), 1)
        XCTAssertEqual(SwipeGestureProfile.flickDurationMs(distance: .infinity), 1)
        let plan = SwipeGestureProfile.plan(deltaX: -320, deltaY: 0, durationMs: 160)
        XCTAssertFalse(plan.momentum.isEmpty, "a swipe at that duration is planned as a flick")
    }
}

final class SwipeMovementToolTests: XCTestCase {

    private func call(_ args: [String: JSONValue], screen: ScrollingScreen?, input: StubInput,
                      describer: StubDescriber = StubDescriber()) -> (text: String, isError: Bool) {
        let policy = PermissionPolicy(skipPermissions: true, config: nil)
        let server = MCPServer(policy: policy, transport: .stdio)
        screen?.count = { input.swipeCalls.count }
        let bridge = StubBridge()
        bridge.windowInfo = WindowInfo(windowID: 1, position: .zero, size: CGSize(width: 100, height: 200), pid: 1)
        let registry = makeTestRegistry(bridge: bridge, input: input, describer: describer,
                                        ocrDescriber: describer, ocrOverride: screen)
        MirroirMCP.registerInputTools(server: server, registry: registry, policy: policy)
        let request = JSONRPCRequest(
            jsonrpc: "2.0", id: .number(1), method: "tools/call",
            params: .object(["name": .string("swipe"), "arguments": .object(args)]))
        guard let response = server.handleRequest(request),
              case .object(let result) = response.result,
              case .array(let content) = result["content"],
              case .object(let first) = content.first,
              case .string(let text) = first["text"] else { return ("", false) }
        if case .bool(let isError) = result["isError"] { return (text, isError) }
        return (text, false)
    }

    private let up: [String: JSONValue] = ["from_x": .number(50), "from_y": .number(150),
                                           "to_x": .number(50), "to_y": .number(50)]

    func testASwipeThatMovesIsSentOnce() {
        let input = StubInput()
        let reply = call(up, screen: ScrollingScreen { _ in true }, input: input)
        XCTAssertEqual(reply.text, "Swiped from (50,150) to (50,50)")
        XCTAssertEqual(input.swipeCalls.count, 1)
    }

    private let left: [String: JSONValue] = ["from_x": .number(90), "from_y": .number(100),
                                             "to_x": .number(10), "to_y": .number(100)]

    func testAHorizontalSwipeThatMovesItsRowIsSentOnceUnderStaticText() {
        let input = StubInput()
        let reply = call(left, screen: ScrollingScreen(carousel: true) { _ in true }, input: input)
        XCTAssertEqual(reply.text, "Swiped from (90,100) to (10,100)")
        XCTAssertEqual(input.swipeCalls.count, 1, "the carousel moved: judged on its row, not the static list")
    }

    /// Measured on an App Store carousel: a slow swipe springs back, a flick pages it.
    func testAHorizontalSwipeThatMovesNothingIsSentAgainAsAFlick() {
        let input = StubInput()
        let reply = call(left, screen: ScrollingScreen(carousel: true) { $0 == 2 }, input: input)
        XCTAssertFalse(reply.isError)
        XCTAssertEqual(input.swipeCalls.map(\.durationMs), [EnvConfig.defaultSwipeDurationMs, 40],
                       "80 points at 2000 points per second is a 40 ms flick")
        XCTAssertTrue(reply.text.contains("was sent again as a flick"), reply.text)
        XCTAssertTrue(reply.text.contains("the second moved the screen"), reply.text)
    }

    func testAHorizontalRowThatNeverMovesSaysTheFlickFailedToo() {
        let input = StubInput()
        let reply = call(left, screen: ScrollingScreen(carousel: true) { _ in false }, input: input)
        XCTAssertFalse(reply.isError)
        XCTAssertTrue(reply.text.contains("also after a second swipe sent as a flick"), reply.text)
        XCTAssertEqual(input.swipeCalls.count, 2)
    }

    func testAHorizontalFlickThatMovesNothingIsSentAgainUnchanged() {
        var args = left
        args["duration_ms"] = .number(20)
        let input = StubInput()
        let reply = call(args, screen: ScrollingScreen(carousel: true) { _ in false }, input: input)
        XCTAssertEqual(input.swipeCalls.map(\.durationMs), [20, 20])
        XCTAssertFalse(reply.text.contains("as a flick"), reply.text)
    }

    /// The retry keeps the current delivery route instead of forcing HID, so
    /// reaching the end of a list does not steal macOS focus or the pointer.
    func testTheSecondSwipeKeepsBackgroundRouteInsteadOfForcingHID() {
        let input = StubInput()
        _ = call(up, screen: ScrollingScreen { $0 == 2 }, input: input)
        XCTAssertEqual(input.swipeHIDOnly, [false, false])
    }

    func testAVerticalStillSwipeIsSentAgainUnchanged() {
        let input = StubInput()
        let reply = call(up, screen: ScrollingScreen { _ in false }, input: input)
        XCTAssertFalse(reply.text.contains("flick"), reply.text)
        XCTAssertEqual(input.swipeCalls.map(\.durationMs),
                       [EnvConfig.defaultSwipeDurationMs, EnvConfig.defaultSwipeDurationMs])
    }

    func testAStillSwipeIsSentOnceMoreAndReportedWhenStillAgain() {
        let input = StubInput()
        let reply = call(up, screen: ScrollingScreen { _ in false }, input: input)
        XCTAssertFalse(reply.isError, "the end of a list is not a failed call")
        XCTAssertTrue(reply.text.contains("the screen did not move, also after a second swipe"), reply.text)
        XCTAssertEqual(input.swipeCalls.count, 2)
    }

    func testADroppedSwipeIsRecoveredByTheSecond() {
        let input = StubInput()
        let reply = call(up, screen: ScrollingScreen { $0 >= 2 }, input: input)
        XCTAssertTrue(reply.text.contains("the second moved the screen"), reply.text)
        XCTAssertEqual(input.swipeCalls.count, 2)
    }

    func testAnAnimatedScreenAtTheEndOfAListIsStillAndSaidSo() {
        let input = StubInput()
        let reply = call(up, screen: ScrollingScreen(animated: true) { _ in false }, input: input)
        XCTAssertTrue(reply.text.contains("the screen did not move"), reply.text)
        XCTAssertEqual(input.swipeCalls.count, 2)
    }

    func testNoScreenReadLeavesTheSwipeAsItWas() {
        let input = StubInput()
        let reply = call(up, screen: nil, input: input)
        XCTAssertEqual(reply.text, "Swiped from (50,150) to (50,50)")
        XCTAssertEqual(input.swipeCalls.count, 1)
    }

    func testWithExpectTheExpectationDecidesAndNothingIsResent() {
        let input = StubInput()
        let describer = StubDescriber()
        describer.describeResult = ScreenDescriber.DescribeResult(
            elements: [TapPoint(text: "Row 40", tapX: 50, tapY: 100, confidence: 0.95)], screenshotBase64: "")
        var args = up
        args["expect"] = .string("Row 40")
        let reply = call(args, screen: nil, input: input, describer: describer)
        XCTAssertFalse(reply.isError, reply.text)
        XCTAssertEqual(input.swipeCalls.count, 1)
    }
}

final class SwipeBandTests: XCTestCase {
    private let content: ClosedRange<Double> = 0.1 ... 0.9

    func testAHorizontalSwipeIsJudgedOnItsRow() {
        let band = SwipeMovement.band(fromX: 300, fromY: 400, toX: 60, toY: 400, windowHeight: 800, content: content)
        XCTAssertEqual(band.lowerBound, 0.5 - SwipeMovement.horizontalRowHalfHeight, accuracy: 1e-9)
        XCTAssertEqual(band.upperBound, 0.5 + SwipeMovement.horizontalRowHalfHeight, accuracy: 1e-9)
    }

    func testAVerticalSwipeKeepsTheContentBand() {
        XCTAssertEqual(SwipeMovement.band(fromX: 200, fromY: 600, toX: 200, toY: 200, windowHeight: 800,
                                          content: content), content)
    }

    func testADiagonalSwipeThatIsMostlyVerticalKeepsTheContentBand() {
        XCTAssertEqual(SwipeMovement.band(fromX: 100, fromY: 600, toX: 200, toY: 200, windowHeight: 800,
                                          content: content), content)
    }

    func testARowBandIsClampedToTheContentBand() {
        let top = SwipeMovement.band(fromX: 300, fromY: 90, toX: 60, toY: 90, windowHeight: 800, content: content)
        XCTAssertEqual(top.lowerBound, content.lowerBound)
        let outside = SwipeMovement.band(fromX: 300, fromY: 790, toX: 60, toY: 790, windowHeight: 800,
                                         content: 0.1 ... 0.8)
        XCTAssertEqual(outside, 0.1 ... 0.8, "a row outside the content band falls back to the content band")
    }

    func testNoWindowHeightKeepsTheContentBand() {
        XCTAssertEqual(SwipeMovement.band(fromX: 300, fromY: 400, toX: 60, toY: 400, windowHeight: 0,
                                          content: content), content)
    }
}
