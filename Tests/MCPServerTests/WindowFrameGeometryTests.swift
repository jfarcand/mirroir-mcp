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
// ABOUTME: Tests for a window frame's geometry: lent pixels, dirty-rect conversion, and pixel to tap-point mapping.
// ABOUTME: Covers Larger display mode, where the content sits inside dark borders and taps scale like describe_screen's.

import CoreGraphics
import CoreVideo
import Foundation
import XCTest
@testable import mirroir_mcp

final class WindowFrameGeometryTests: XCTestCase {

    func testFrameViewLendsThePixels() throws {
        let frame = try WindowFrameFixtures.frame(width: 8, height: 4, sequence: 1, shade: 0x40)
        let pixel = frame.withFrameView { $0.rgb(x: 1, y: 0) }
        XCTAssertEqual(pixel?.red, 0xBF)
        XCTAssertEqual(pixel?.green, 0x40)
        XCTAssertEqual(frame.bounds, RFBRect(x: 0, y: 0, width: 8, height: 4))
        XCTAssertEqual(frame.backingScale, 2)
    }

    func testDirtyRectsBecomeWholePixelsInsideTheFrame() {
        XCTAssertEqual(WindowFrameStream.dirtyRects(nil, width: 100, height: 50),
                       [RFBRect(x: 0, y: 0, width: 100, height: 50)])
        XCTAssertEqual(WindowFrameStream.dirtyRects([], width: 100, height: 50),
                       [RFBRect(x: 0, y: 0, width: 100, height: 50)])
        XCTAssertEqual(WindowFrameStream.dirtyRects([CGRect(x: 0.5, y: 1.2, width: 10, height: 10)], width: 100, height: 50),
                       [RFBRect(x: 0, y: 1, width: 11, height: 11)])
        XCTAssertEqual(WindowFrameStream.dirtyRects([CGRect(x: 90, y: 40, width: 30, height: 30)], width: 100, height: 50),
                       [RFBRect(x: 90, y: 40, width: 10, height: 10)])
        XCTAssertEqual(WindowFrameStream.dirtyRects([CGRect(x: 200, y: 200, width: 5, height: 5), .null],
                                                    width: 100, height: 50),
                       [RFBRect(x: 0, y: 0, width: 100, height: 50)], "nothing inside: the whole frame")
    }

    func testPixelMapsToWindowPointsAtTheBackingScale() throws {
        let frame = try WindowFrameFixtures.frame(width: 400, height: 800, sequence: 1)
        let mapping = frame.pointMapping()
        XCTAssertFalse(mapping.bordersDetected)
        XCTAssertEqual(mapping.windowPoint(pixelX: 100, pixelY: 300), CGPoint(x: 50, y: 150))
    }

    func testLargerDisplayBordersScaleLikeDescribe() throws {
        // Content in the top-left 320x640 pixels, dark borders right and bottom.
        let buffer = try WindowFrameFixtures.pixelBuffer(width: 400, height: 800)
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            for row in 0..<800 {
                for column in 0..<400 where row >= 640 || column >= 320 {
                    let offset = row * rowBytes + column * 4
                    bytes[offset] = 0; bytes[offset + 1] = 0; bytes[offset + 2] = 0
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let frame = WindowFrame(pixelBuffer: buffer, pixelWidth: 400, pixelHeight: 800, windowID: 1,
                                windowSize: CGSize(width: 200, height: 400), dirtyRects: [], sequence: 1,
                                deliveredAt: 0)
        let mapping = frame.pointMapping()
        XCTAssertTrue(mapping.bordersDetected)
        let point = mapping.windowPoint(pixelX: 160, pixelY: 320)
        XCTAssertEqual(point.x, 100, accuracy: 0.001)
        XCTAssertEqual(point.y, 200, accuracy: 0.001)

        // The same pixel read as text by OCR lands on the same tap point.
        let element = mapping.element(text: "x", bbox: CGRect(x: 0.4, y: 0.6, width: 0, height: 0), confidence: 1)
        XCTAssertEqual(element.tapX, point.x, accuracy: 0.001)
        XCTAssertEqual(element.textTopY, point.y, accuracy: 0.001)
    }
}
