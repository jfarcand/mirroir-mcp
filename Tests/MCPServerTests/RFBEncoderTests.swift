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
// ABOUTME: Tests Raw, Hextile and Tight-JPEG encoding by decoding the bytes back: exact pixels for Raw/Hextile, ImageIO within tolerance for JPEG.
// ABOUTME: Also hand-built Hextile golden vectors, the Tight compact length, the 2048 px split and the encoder choice per client.

import ImageIO
import XCTest
@testable import mirroir_mcp

final class RFBEncoderTests: XCTestCase {

    private let rgb565 = RFBPixelFormat(bitsPerPixel: 16, depth: 16, bigEndian: true, trueColour: true,
                                        redMax: 31, greenMax: 63, blueMax: 31,
                                        redShift: 11, greenShift: 5, blueShift: 0)

    /// Frames that exercise every Hextile tile kind: solid areas, two-colour
    /// text-like strokes, many-colour gradients and partial edge tiles.
    private var frames: [TestFrame] {
        [
            TestFrame(width: 40, height: 37) { _, _ in (10, 20, 30) },
            TestFrame(width: 40, height: 37, rowPadding: 8) { x, y in
                (x % 7 == 0 || y == 5) ? (0, 0, 0) : (255, 255, 255)
            },
            TestFrame(width: 16, height: 16) { x, y in
                if x < 4, y < 4 { return (255, 0, 0) }
                if x >= 8, x < 12, y >= 8 { return (0, 0, 255) }
                return (255, 255, 255)
            },
            TestFrame(width: 33, height: 20) { x, y in (UInt8(x * 7), UInt8(y * 11), UInt8((x + y) * 3)) },
            TestFrame(width: 50, height: 50) { x, y in
                if x < 16 { return (200, 0, 0) }
                if x < 32 { return (x + y) % 5 == 0 ? (0, 0, 255) : (0, 255, 0) }
                return (x / 4 % 3 == 0) ? (9, 9, 9) : ((y / 3 % 2 == 0) ? (90, 0, 90) : (0, 90, 90))
            },
        ]
    }

    private func roundTripHextile(_ frame: TestFrame, rect: RFBRect, format: RFBPixelFormat) throws {
        let converter = try RFBPixelConverter(format: format)
        let (body, expected) = try frame.withView { view in
            (RFBHextileEncoder.encode(view, rect: rect, converter: converter), converter.values(of: view, in: rect))
        }
        var decoder = TestRFBDecoder(format: format, width: frame.width, height: frame.height)
        try decoder.decodeHextile(body, rect: rect)
        XCTAssertEqual(decoder.values(in: rect), expected, "\(frame.width)x\(frame.height) \(rect) \(format)")
    }

    func testRawRoundTrips() throws {
        for frame in frames {
            for format in [RFBPixelFormat.bgra32, rgb565] {
                let converter = try RFBPixelConverter(format: format)
                let rect = RFBRect(x: 3, y: 2, width: frame.width - 5, height: frame.height - 4)
                let (body, expected) = try frame.withView { view in
                    (RFBRawEncoder.encode(view, rect: rect, converter: converter),
                     converter.values(of: view, in: rect))
                }
                var decoder = TestRFBDecoder(format: format, width: frame.width, height: frame.height)
                try decoder.decodeRaw(body, rect: rect)
                XCTAssertEqual(decoder.values(in: rect), expected)
            }
        }
    }

    func testHextileRoundTripsForEveryFrameFormatAndOffset() throws {
        let bgr233 = RFBPixelFormat(bitsPerPixel: 8, depth: 8, bigEndian: false, trueColour: true,
                                    redMax: 7, greenMax: 7, blueMax: 3, redShift: 0, greenShift: 3, blueShift: 6)
        for frame in frames {
            for format in [RFBPixelFormat.bgra32, rgb565, bgr233] {
                try roundTripHextile(frame, rect: RFBRect(x: 0, y: 0, width: frame.width, height: frame.height),
                                     format: format)
                try roundTripHextile(frame, rect: RFBRect(x: 5, y: 3, width: frame.width - 7, height: frame.height - 6),
                                     format: format)
            }
        }
    }

    func testHextileUsesEveryTileKind() throws {
        let converter = try RFBPixelConverter(format: .bgra32)
        var allMasks: Set<UInt8> = []
        for frame in frames {
            let body = try frame.withView { view in
                RFBHextileEncoder.encode(view, rect: view.bounds, converter: converter)
            }
            var decoder = TestRFBDecoder(format: .bgra32, width: frame.width, height: frame.height)
            allMasks.formUnion(try decoder.decodeHextile(body, rect: RFBRect(x: 0, y: 0, width: frame.width,
                                                                             height: frame.height)))
        }
        XCTAssertTrue(allMasks.contains(1), "raw tile")
        XCTAssertTrue(allMasks.contains(0), "solid tile carrying the background")
        XCTAssertTrue(allMasks.contains(2), "solid tile with a new background")
        XCTAssertTrue(allMasks.contains { $0 & 8 != 0 && $0 & 16 == 0 }, "monochrome subrects")
        XCTAssertTrue(allMasks.contains { $0 & 16 != 0 }, "coloured subrects")
    }

    /// Golden bytes worked out by hand from rfbproto, independent of the
    /// test decoder: a solid 16x16 tile, then a tile with the same background
    /// (carried, mask 0).
    func testHextileGoldenSolidTiles() throws {
        let frame = TestFrame(width: 32, height: 16) { _, _ in (1, 2, 3) }
        let body = try frame.withView { view in
            RFBHextileEncoder.encode(view, rect: view.bounds, converter: try RFBPixelConverter(format: .bgra32))
        }
        XCTAssertEqual(body, [0x02, 3, 2, 1, 0, 0x00])
    }

    /// A 5x3 tile, white background, one black 2x1 run at (2, 1): background
    /// and foreground specified, one subrect with x=2 in the high nibble and
    /// y=1 in the low one, sized (2-1) << 4 | (1-1).
    func testHextileGoldenMonochromeTile() throws {
        let frame = TestFrame(width: 5, height: 3) { x, y in (y == 1 && (x == 2 || x == 3)) ? (0, 0, 0) : (255, 255, 255) }
        let body = try frame.withView { view in
            RFBHextileEncoder.encode(view, rect: view.bounds, converter: try RFBPixelConverter(format: .bgra32))
        }
        XCTAssertEqual(body, [0x0E, 255, 255, 255, 0, 0, 0, 0, 0, 1, 0x21, 0x10])
    }

    func testTightCompactLength() {
        XCTAssertEqual(RFBTightJPEGEncoder.compactLength(0), [0x00])
        XCTAssertEqual(RFBTightJPEGEncoder.compactLength(127), [0x7F])
        XCTAssertEqual(RFBTightJPEGEncoder.compactLength(128), [0x80, 0x01])
        XCTAssertEqual(RFBTightJPEGEncoder.compactLength(10_000), [0x90, 0x4E])  // rfbproto's example
        XCTAssertEqual(RFBTightJPEGEncoder.compactLength(16_383), [0xFF, 0x7F])
        XCTAssertEqual(RFBTightJPEGEncoder.compactLength(16_384), [0x80, 0x80, 0x01])
        XCTAssertEqual(RFBTightJPEGEncoder.compactLength(4_194_303), [0xFF, 0xFF, 0xFF])
    }

    /// Parse a Tight JPEG body and decode its JFIF through ImageIO.
    private func decodeTightJPEG(_ body: [UInt8]) throws -> CGImage {
        XCTAssertEqual(body.first, 0x90)
        var length = 0
        var offset = 1
        for index in 0..<3 {
            let byte = Int(body[offset])
            offset += 1
            length |= (index == 2 ? byte : byte & 0x7F) << (7 * index)
            if index == 2 || byte & 0x80 == 0 { break }
        }
        XCTAssertEqual(offset + length, body.count)
        let jpeg = Data(body[offset...])
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw RFBTestError.truncated("jpeg")
        }
        return image
    }

    /// RGBA8 pixels of a decoded image.
    private func rgba(_ image: CGImage) throws -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: image.width, height: image.height,
                                          bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { throw RFBTestError.badFrameGeometry }
        return pixels
    }

    func testTightJPEGDecodesWithinTolerance() throws {
        let frame = TestFrame(width: 64, height: 48) { x, y in
            x < 32 ? (220, 40, 40) : (y < 24 ? (40, 200, 60) : (30, 60, 210))
        }
        let rect = RFBRect(x: 0, y: 0, width: 64, height: 48)
        let body = try frame.withView { view in
            try RFBTightJPEGEncoder.encode(view, rect: rect, format: .bgra32, qualityLevel: 9)
        }
        let image = try decodeTightJPEG(body)
        XCTAssertEqual(image.width, 64)
        XCTAssertEqual(image.height, 48)
        let pixels = try rgba(image)
        // Sample away from colour edges, where JPEG ringing is expected.
        for (x, y, red, green, blue) in [(8, 8, 220, 40, 40), (50, 8, 40, 200, 60), (50, 40, 30, 60, 210)] {
            let base = (y * 64 + x) * 4
            XCTAssertEqual(Int(pixels[base]), red, accuracy: 12, "red at \(x),\(y)")
            XCTAssertEqual(Int(pixels[base + 1]), green, accuracy: 12, "green at \(x),\(y)")
            XCTAssertEqual(Int(pixels[base + 2]), blue, accuracy: 12, "blue at \(x),\(y)")
        }
    }

    func testTightJPEGRefusesEightBitAndWideRects() throws {
        let frame = TestFrame(width: 8, height: 8) { _, _ in (1, 1, 1) }
        var eightBit = RFBPixelFormat.bgra32
        eightBit.bitsPerPixel = 8
        try frame.withView { view in
            XCTAssertThrowsError(try RFBTightJPEGEncoder.encode(view, rect: view.bounds, format: eightBit,
                                                                qualityLevel: 5))
            XCTAssertThrowsError(try RFBTightJPEGEncoder.encode(
                view, rect: RFBRect(x: 0, y: 0, width: 2049, height: 1), format: .bgra32, qualityLevel: 5))
        }
    }

    func testLowerQualityLevelGivesSmallerJPEG() throws {
        let frame = TestFrame(width: 64, height: 64) { x, y in (UInt8(x * 4), UInt8(y * 4), UInt8((x * y) % 256)) }
        let (low, high) = try frame.withView { view in
            (try RFBTightJPEGEncoder.encode(view, rect: view.bounds, format: .bgra32, qualityLevel: 0),
             try RFBTightJPEGEncoder.encode(view, rect: view.bounds, format: .bgra32, qualityLevel: 9))
        }
        XCTAssertLessThan(low.count, high.count)
    }

    // MARK: - Encoder choice

    func testDispatcherFollowsClientPreference() throws {
        let frame = TestFrame(width: 20, height: 20) { x, _ in x < 10 ? (0, 0, 0) : (255, 255, 255) }
        let converter = try RFBPixelConverter(format: .bgra32)
        let dirty = [RFBRect(x: -5, y: 15, width: 10, height: 10), RFBRect(x: 30, y: 0, width: 5, height: 5)]
        func encodings(_ list: [Int32]) throws -> [Int32] {
            try frame.withView { view in
                RFBRectEncoder.encode(view, dirtyRects: dirty, converter: converter,
                                      capabilities: RFBClientCapabilities(encodings: list)).map(\.encoding)
            }
        }
        XCTAssertEqual(try encodings([]), [RFBEncoding.raw])
        XCTAssertEqual(try encodings([RFBEncoding.hextile, RFBEncoding.raw]), [RFBEncoding.hextile])
        XCTAssertEqual(try encodings([RFBEncoding.raw, RFBEncoding.hextile]), [RFBEncoding.raw])
        XCTAssertEqual(try encodings([RFBEncoding.tight, RFBEncoding.hextile]), [RFBEncoding.hextile])
        XCTAssertEqual(try encodings([RFBEncoding.tight, RFBEncoding.hextile, -25]), [RFBEncoding.tight])
        let clipped = try frame.withView { view in
            RFBRectEncoder.encode(view, dirtyRects: dirty, converter: converter,
                                  capabilities: RFBClientCapabilities()).map(\.rect)
        }
        XCTAssertEqual(clipped, [RFBRect(x: 0, y: 15, width: 5, height: 5)])
    }

    func testEightBitClientFallsBackFromTight() throws {
        let frame = TestFrame(width: 8, height: 8) { _, _ in (1, 1, 1) }
        let bgr233 = RFBPixelFormat(bitsPerPixel: 8, depth: 8, bigEndian: false, trueColour: true,
                                    redMax: 7, greenMax: 7, blueMax: 3, redShift: 0, greenShift: 3, blueShift: 6)
        let rects = try frame.withView { view in
            RFBRectEncoder.encode(view, dirtyRects: [view.bounds], converter: try RFBPixelConverter(format: bgr233),
                                  capabilities: RFBClientCapabilities(encodings: [RFBEncoding.tight, -30]))
        }
        XCTAssertEqual(rects.map(\.encoding), [RFBEncoding.raw])
    }

    func testTightRectsWiderThan2048AreSplit() throws {
        let frame = TestFrame(width: 4100, height: 2) { x, _ in (UInt8(x % 256), 0, 0) }
        let rects = try frame.withView { view in
            RFBRectEncoder.encode(view, dirtyRects: [view.bounds], converter: try RFBPixelConverter(format: .bgra32),
                                  capabilities: RFBClientCapabilities(encodings: [RFBEncoding.tight, -28]))
        }
        XCTAssertEqual(rects.map(\.rect), [RFBRect(x: 0, y: 0, width: 2048, height: 2),
                                           RFBRect(x: 2048, y: 0, width: 2048, height: 2),
                                           RFBRect(x: 4096, y: 0, width: 4, height: 2)])
        XCTAssertTrue(rects.allSatisfy { $0.encoding == RFBEncoding.tight && $0.payload.first == 0x90 })
    }
}
