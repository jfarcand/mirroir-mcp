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
// ABOUTME: Tests PIXEL_FORMAT serialization and validation and the BGRA conversion into 8, 16 and 32 bpp formats of either byte order.
// ABOUTME: Expected wire bytes are worked out by hand per format, including padded capture rows.

import XCTest
@testable import mirroir_mcp

final class RFBPixelFormatTests: XCTestCase {

    private func format(bpp: UInt8, depth: UInt8, bigEndian: Bool, max: (UInt16, UInt16, UInt16),
                        shift: (UInt8, UInt8, UInt8), trueColour: Bool = true) -> RFBPixelFormat {
        RFBPixelFormat(bitsPerPixel: bpp, depth: depth, bigEndian: bigEndian, trueColour: trueColour,
                       redMax: max.0, greenMax: max.1, blueMax: max.2,
                       redShift: shift.0, greenShift: shift.1, blueShift: shift.2)
    }

    private var rgb565BigEndian: RFBPixelFormat {
        format(bpp: 16, depth: 16, bigEndian: true, max: (31, 63, 31), shift: (11, 5, 0))
    }

    /// One pixel of pure orange (255, 128, 0) converted to `format`.
    private func orangeBytes(_ format: RFBPixelFormat) throws -> [UInt8] {
        let frame = TestFrame(width: 1, height: 1) { _, _ in (255, 128, 0) }
        return try frame.withView { view in
            var out: [UInt8] = []
            try RFBPixelConverter(format: format).appendPixels(of: view, in: view.bounds, to: &out)
            return out
        }
    }

    func testSerializeAndReadRoundTrip() {
        let bytes = rgb565BigEndian.serialized()
        XCTAssertEqual(bytes, [16, 16, 1, 1, 0, 31, 0, 63, 0, 31, 11, 5, 0, 0, 0, 0])
        var reader = RFBByteReader(bytes)
        XCTAssertEqual(RFBPixelFormat.read(from: &reader), rgb565BigEndian)
        var short = RFBByteReader(Array(bytes.prefix(15)))
        XCTAssertNil(RFBPixelFormat.read(from: &short))
    }

    func testNonZeroFlagsReadAsTrue() {
        var bytes = RFBPixelFormat.bgra32.serialized()
        bytes[2] = 0x80
        bytes[3] = 0x02
        var reader = RFBByteReader(bytes)
        let parsed = RFBPixelFormat.read(from: &reader)
        XCTAssertEqual(parsed?.bigEndian, true)
        XCTAssertEqual(parsed?.trueColour, true)
    }

    func testColourMapFormatIsRefused() {
        let colourMap = format(bpp: 8, depth: 8, bigEndian: false, max: (0, 0, 0), shift: (0, 0, 0),
                               trueColour: false)
        XCTAssertThrowsError(try RFBPixelConverter(format: colourMap)) { error in
            guard case .unsupportedPixelFormat(let reason)? = error as? RFBProtocolError else {
                return XCTFail("\(error)")
            }
            XCTAssertTrue(reason.contains("colour-map"))
        }
    }

    func testInvalidTrueColourFormatsAreRefused() {
        let invalid = [
            format(bpp: 24, depth: 24, bigEndian: false, max: (255, 255, 255), shift: (16, 8, 0)),
            format(bpp: 16, depth: 16, bigEndian: false, max: (30, 63, 31), shift: (11, 5, 0)),
            format(bpp: 16, depth: 16, bigEndian: false, max: (31, 63, 31), shift: (12, 5, 0)),
            format(bpp: 8, depth: 8, bigEndian: false, max: (0, 7, 3), shift: (0, 3, 6)),
        ]
        for candidate in invalid {
            XCTAssertThrowsError(try RFBPixelConverter(format: candidate), "\(candidate)")
        }
    }

    func testNativeFormatKeepsCapturedBytes() throws {
        XCTAssertEqual(try orangeBytes(.bgra32), [0, 128, 255, 0xFF])
    }

    func testRGBX32LittleEndian() throws {
        // noVNC's format: red in the low byte.
        let rgbx = format(bpp: 32, depth: 24, bigEndian: false, max: (255, 255, 255), shift: (0, 8, 16))
        XCTAssertEqual(try orangeBytes(rgbx), [255, 128, 0, 0])
    }

    func testBGRA32BigEndian() throws {
        let bigEndian = format(bpp: 32, depth: 24, bigEndian: true, max: (255, 255, 255), shift: (16, 8, 0))
        XCTAssertEqual(try orangeBytes(bigEndian), [0, 255, 128, 0])
    }

    func testRGB565BothByteOrders() throws {
        // red 31 << 11 | green round(128 * 63 / 255) = 32 << 5 | blue 0 = 0xFC00
        XCTAssertEqual(try orangeBytes(rgb565BigEndian), [0xFC, 0x00])
        var little = rgb565BigEndian
        little.bigEndian = false
        XCTAssertEqual(try orangeBytes(little), [0x00, 0xFC])
    }

    func testBGR233EightBit() throws {
        // TigerVNC's 8-bit format: red 3 bits at 0, green 3 bits at 3, blue 2 bits at 6.
        let bgr233 = format(bpp: 8, depth: 8, bigEndian: false, max: (7, 7, 3), shift: (0, 3, 6))
        // red 7, green round(128 * 7 / 255) = 4, blue 0 -> 0b00_100_111
        XCTAssertEqual(try orangeBytes(bgr233), [0b0010_0111])
    }

    func testChannelScalingRoundsAndHitsTheExtremes() throws {
        let converter = try RFBPixelConverter(format: rgb565BigEndian)
        XCTAssertEqual(converter.value(red: 0, green: 0, blue: 0), 0)
        XCTAssertEqual(converter.value(red: 255, green: 255, blue: 255), 0xFFFF)
        XCTAssertEqual(converter.value(red: 0, green: 0, blue: 4), 0)
        XCTAssertEqual(converter.value(red: 0, green: 0, blue: 5), 1)
    }

    func testPaddedRowsAndSubRectangles() throws {
        let frame = TestFrame(width: 5, height: 4, rowPadding: 12) { x, y in (UInt8(x), UInt8(y), 7) }
        let rect = RFBRect(x: 1, y: 2, width: 3, height: 2)
        for target in [RFBPixelFormat.bgra32,
                       format(bpp: 32, depth: 24, bigEndian: true, max: (255, 255, 255), shift: (0, 8, 16))] {
            let converter = try RFBPixelConverter(format: target)
            let (bytes, values) = try frame.withView { view -> ([UInt8], [UInt32]) in
                var out: [UInt8] = []
                converter.appendPixels(of: view, in: rect, to: &out)
                return (out, converter.values(of: view, in: rect))
            }
            var decoder = TestRFBDecoder(format: target, width: 5, height: 4)
            try decoder.decodeRaw(bytes, rect: rect)
            XCTAssertEqual(decoder.values(in: rect), values)
            XCTAssertEqual(values[0], converter.value(red: 1, green: 2, blue: 7))
            XCTAssertEqual(values[5], converter.value(red: 3, green: 3, blue: 7))
        }
    }

    func testFrameViewRejectsShortBuffers() {
        let bytes = [UInt8](repeating: 0, count: 31)
        bytes.withUnsafeBytes { raw in
            XCTAssertNil(RFBFrameView(bytes: raw, width: 4, height: 2, bytesPerRow: 16))
            XCTAssertNil(RFBFrameView(bytes: raw, width: 4, height: 1, bytesPerRow: 12))
        }
    }
}
