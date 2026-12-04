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
// ABOUTME: Tests the shared screenshot redraw and PNG encoder on images drawn in the test.
// ABOUTME: Real CoreGraphics and ImageIO; no screen capture.

import CoreGraphics
import ImageIO
import XCTest
@testable import HelperLib

final class ImageCodecTests: XCTestCase {

    private func image(width: Int, height: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    func testARedrawHasTheAskedSize() throws {
        let redrawn = try XCTUnwrap(ImageCodec.redraw(try image(width: 40, height: 80), width: 20, height: 30))
        XCTAssertEqual(redrawn.width, 20)
        XCTAssertEqual(redrawn.height, 30)
    }

    func testARedrawToNoPixelsIsRefused() throws {
        XCTAssertNil(ImageCodec.redraw(try image(width: 4, height: 4), width: 0, height: 4))
        XCTAssertNil(ImageCodec.redraw(try image(width: 4, height: 4), width: 4, height: -1))
    }

    func testAnEncodedPNGDecodesToTheSameSize() throws {
        let data = try XCTUnwrap(ImageCodec.encodePNG(try image(width: 12, height: 7)))
        XCTAssertEqual(Array(data.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(decoded.width, 12)
        XCTAssertEqual(decoded.height, 7)
    }
}
