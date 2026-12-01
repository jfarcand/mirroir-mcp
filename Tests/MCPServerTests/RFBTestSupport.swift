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
// ABOUTME: Test-only RFB helpers: synthetic BGRA frames and a client-side decoder for Raw and Hextile written from rfbproto, not from the encoder.
// ABOUTME: Decoding encoder output back to pixel values is how the encoder tests check every byte the server would send.

import Foundation
import XCTest
@testable import mirroir_mcp

/// Why a test helper could not run.
enum RFBTestError: Error {
    case badFrameGeometry
    case truncated(String)
    case badHextileMask(UInt8)
}

/// A BGRA frame held in an array, with optional row padding like a CVPixelBuffer.
struct TestFrame {
    let width: Int
    let height: Int
    let bytesPerRow: Int
    var bytes: [UInt8]

    /// A frame whose pixel (x, y) is `colour(x, y)` as (red, green, blue).
    init(width: Int, height: Int, rowPadding: Int = 0, colour: (Int, Int) -> (UInt8, UInt8, UInt8)) {
        self.width = width
        self.height = height
        bytesPerRow = width * 4 + rowPadding
        bytes = [UInt8](repeating: 0xEE, count: bytesPerRow * height)
        for y in 0..<height {
            for x in 0..<width {
                let (red, green, blue) = colour(x, y)
                let base = y * bytesPerRow + x * 4
                bytes[base] = blue
                bytes[base + 1] = green
                bytes[base + 2] = red
                bytes[base + 3] = 0xFF
            }
        }
    }

    /// Run `body` with a view over the frame.
    func withView<T>(_ body: (RFBFrameView) throws -> T) throws -> T {
        try bytes.withUnsafeBytes { raw in
            guard let view = RFBFrameView(bytes: raw, width: width, height: height, bytesPerRow: bytesPerRow) else {
                throw RFBTestError.badFrameGeometry
            }
            return try body(view)
        }
    }
}

/// A client-side decoder producing pixel values, so encoder output can be
/// compared exactly with `RFBPixelConverter.values`.
struct TestRFBDecoder {
    let format: RFBPixelFormat
    let width: Int
    let height: Int
    private(set) var pixels: [UInt32]

    init(format: RFBPixelFormat, width: Int, height: Int) {
        self.format = format
        self.width = width
        self.height = height
        pixels = [UInt32](repeating: 0xDEAD_BEEF, count: width * height)
    }

    /// Pixel values of a rectangle of the decoded framebuffer.
    func values(in rect: RFBRect) -> [UInt32] {
        var out: [UInt32] = []
        for y in rect.y..<(rect.y + rect.height) {
            for x in rect.x..<(rect.x + rect.width) { out.append(pixels[y * width + x]) }
        }
        return out
    }

    /// The bits of a pixel value that carry colour; the rest are unused and
    /// may hold anything (the capture's alpha byte, for instance).
    var colourBits: UInt32 {
        UInt32(format.redMax) << UInt32(format.redShift) | UInt32(format.greenMax) << UInt32(format.greenShift)
            | UInt32(format.blueMax) << UInt32(format.blueShift)
    }

    /// Read one PIXEL in the format's size and byte order, keeping only the colour bits.
    func readPixel(_ bytes: [UInt8], _ offset: inout Int) throws -> UInt32 {
        let size = Int(format.bitsPerPixel) / 8
        guard offset + size <= bytes.count else { throw RFBTestError.truncated("pixel") }
        var value: UInt32 = 0
        for index in 0..<size {
            let byte = UInt32(bytes[offset + index])
            value |= format.bigEndian ? byte << UInt32(8 * (size - 1 - index)) : byte << UInt32(8 * index)
        }
        offset += size
        return value & colourBits
    }

    private mutating func fill(_ rect: RFBRect, _ value: UInt32) {
        for y in rect.y..<(rect.y + rect.height) {
            for x in rect.x..<(rect.x + rect.width) { pixels[y * width + x] = value }
        }
    }

    /// Decode a Raw body into `rect`.
    mutating func decodeRaw(_ body: [UInt8], rect: RFBRect) throws {
        var offset = 0
        for y in rect.y..<(rect.y + rect.height) {
            for x in rect.x..<(rect.x + rect.width) { pixels[y * width + x] = try readPixel(body, &offset) }
        }
        guard offset == body.count else { throw RFBTestError.truncated("raw trailing bytes") }
    }

    /// Decode a Hextile body into `rect`, following rfbproto's rules for
    /// carried-over background and foreground. Returns the tile masks seen.
    @discardableResult
    mutating func decodeHextile(_ body: [UInt8], rect: RFBRect) throws -> [UInt8] {
        var offset = 0
        var background: UInt32?
        var foreground: UInt32?
        var masks: [UInt8] = []
        for tileY in stride(from: rect.y, to: rect.y + rect.height, by: 16) {
            for tileX in stride(from: rect.x, to: rect.x + rect.width, by: 16) {
                let tile = RFBRect(x: tileX, y: tileY, width: min(16, rect.x + rect.width - tileX),
                                   height: min(16, rect.y + rect.height - tileY))
                guard offset < body.count else { throw RFBTestError.truncated("tile mask") }
                let mask = body[offset]
                offset += 1
                masks.append(mask)
                if mask & 1 != 0 {
                    let raw = Array(body[offset..<min(body.count, offset + tile.width * tile.height * format.bytesPerPixel)])
                    try decodeRaw(raw, rect: tile)
                    offset += raw.count
                    background = nil
                    foreground = nil
                    continue
                }
                if mask & 2 != 0 { background = try readPixel(body, &offset) }
                guard let tileBackground = background else { throw RFBTestError.badHextileMask(mask) }
                fill(tile, tileBackground)
                if mask & 4 != 0 {
                    guard mask & 16 == 0 else { throw RFBTestError.badHextileMask(mask) }
                    foreground = try readPixel(body, &offset)
                }
                guard mask & 8 != 0 else { continue }
                guard offset < body.count else { throw RFBTestError.truncated("subrect count") }
                let count = Int(body[offset])
                offset += 1
                for _ in 0..<count {
                    let colour: UInt32
                    if mask & 16 != 0 {
                        colour = try readPixel(body, &offset)
                    } else {
                        guard let tileForeground = foreground else { throw RFBTestError.badHextileMask(mask) }
                        colour = tileForeground
                    }
                    guard offset + 2 <= body.count else { throw RFBTestError.truncated("subrect") }
                    let position = body[offset]
                    let size = body[offset + 1]
                    offset += 2
                    let sub = RFBRect(x: tile.x + Int(position >> 4), y: tile.y + Int(position & 0xF),
                                      width: Int(size >> 4) + 1, height: Int(size & 0xF) + 1)
                    XCTAssertLessThanOrEqual(sub.x + sub.width, tile.x + tile.width)
                    XCTAssertLessThanOrEqual(sub.y + sub.height, tile.y + tile.height)
                    fill(sub, colour)
                }
                if mask & 16 != 0 { foreground = nil }
            }
        }
        guard offset == body.count else { throw RFBTestError.truncated("hextile trailing bytes") }
        return masks
    }
}
