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
// ABOUTME: The RFB PIXEL_FORMAT (RFC 6143 7.4) and the conversion from captured BGRA to any true-colour format a client asks for.
// ABOUTME: Colour-map formats are refused: this server only ever sends true colour and never sends SetColourMapEntries.

import Foundation

/// An RFB PIXEL_FORMAT: 16 bytes on the wire, in ServerInit and SetPixelFormat.
struct RFBPixelFormat: Equatable, Sendable {
    /// Bits per pixel on the wire: 8, 16 or 32.
    var bitsPerPixel: UInt8
    /// Useful bits in a pixel value.
    var depth: UInt8
    /// Multi-byte pixels are big endian when true.
    var bigEndian: Bool
    /// Pixel values are composed from red, green and blue when true; colour
    /// map indices otherwise.
    var trueColour: Bool
    /// Largest red value (2^n - 1).
    var redMax: UInt16
    /// Largest green value (2^n - 1).
    var greenMax: UInt16
    /// Largest blue value (2^n - 1).
    var blueMax: UInt16
    /// Left shift of the red value inside a pixel.
    var redShift: UInt8
    /// Left shift of the green value inside a pixel.
    var greenShift: UInt8
    /// Left shift of the blue value inside a pixel.
    var blueShift: UInt8

    /// Bytes a PIXEL_FORMAT takes on the wire, its 3 padding bytes included.
    static let wireLength = 16

    /// The server's natural format, announced in ServerInit: 32-bit little
    /// endian with red in bits 16-23, green 8-15, blue 0-7. In memory that is
    /// B, G, R, X, the byte order of a `kCVPixelFormatType_32BGRA` capture, so
    /// a client that keeps this format gets the captured rows unchanged.
    static let bgra32 = RFBPixelFormat(
        bitsPerPixel: 32, depth: 24, bigEndian: false, trueColour: true,
        redMax: 255, greenMax: 255, blueMax: 255,
        redShift: 16, greenShift: 8, blueShift: 0)

    /// Bytes per pixel on the wire.
    var bytesPerPixel: Int { Int(bitsPerPixel) / 8 }

    /// The 16 wire bytes.
    func serialized() -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(Self.wireLength)
        out.appendU8(bitsPerPixel)
        out.appendU8(depth)
        out.appendU8(bigEndian ? 1 : 0)
        out.appendU8(trueColour ? 1 : 0)
        out.appendU16(redMax)
        out.appendU16(greenMax)
        out.appendU16(blueMax)
        out.appendU8(redShift)
        out.appendU8(greenShift)
        out.appendU8(blueShift)
        out.appendPadding(3)
        return out
    }

    /// Read a PIXEL_FORMAT, or nil when fewer than 16 bytes remain. Flags are
    /// "non-zero means true" per the spec.
    static func read(from reader: inout RFBByteReader) -> RFBPixelFormat? {
        guard reader.remaining >= wireLength,
              let bpp = reader.u8(), let depth = reader.u8(),
              let bigEndian = reader.u8(), let trueColour = reader.u8(),
              let redMax = reader.u16(), let greenMax = reader.u16(), let blueMax = reader.u16(),
              let redShift = reader.u8(), let greenShift = reader.u8(), let blueShift = reader.u8(),
              reader.skip(3) else { return nil }
        return RFBPixelFormat(
            bitsPerPixel: bpp, depth: depth, bigEndian: bigEndian != 0, trueColour: trueColour != 0,
            redMax: redMax, greenMax: greenMax, blueMax: blueMax,
            redShift: redShift, greenShift: greenShift, blueShift: blueShift)
    }

    /// Check that this server can produce pixels in this format.
    ///
    /// Policy: true colour only. A client asking for a colour map is refused
    /// with `unsupportedPixelFormat` and its connection closes, because sending
    /// true-colour values to a client that reads them as colour-map indices
    /// would draw garbage. RFC 6143 lets a server keep sending true colour
    /// only while the client's format says true colour.
    func validate() throws {
        guard [8, 16, 32].contains(bitsPerPixel) else {
            throw RFBProtocolError.unsupportedPixelFormat(
                reason: "bits-per-pixel \(bitsPerPixel) is not 8, 16 or 32")
        }
        guard trueColour else {
            throw RFBProtocolError.unsupportedPixelFormat(
                reason: "colour-map formats are not supported; ask for true colour")
        }
        for (name, maxValue, shift) in [("red", redMax, redShift), ("green", greenMax, greenShift),
                                        ("blue", blueMax, blueShift)] {
            guard maxValue > 0, maxValue & (maxValue &+ 1) == 0 else {
                throw RFBProtocolError.unsupportedPixelFormat(
                    reason: "\(name)-max \(maxValue) is not 2^n - 1")
            }
            let bits = UInt16.bitWidth - maxValue.leadingZeroBitCount
            guard Int(shift) + bits <= Int(bitsPerPixel) else {
                throw RFBProtocolError.unsupportedPixelFormat(
                    reason: "\(name) does not fit in \(bitsPerPixel) bits at shift \(shift)")
            }
        }
    }
}

/// A read-only view of a captured BGRA frame: 4 bytes per pixel in B, G, R, A
/// order, rows `bytesPerRow` apart (CVPixelBuffer rows are often padded).
///
/// The view borrows memory the caller keeps alive (for a CVPixelBuffer, while
/// its base address is locked), so it is used synchronously and never stored.
struct RFBFrameView {
    /// The frame's bytes.
    let bytes: UnsafeRawBufferPointer
    /// Frame width in pixels.
    let width: Int
    /// Frame height in pixels.
    let height: Int
    /// Distance in bytes between the starts of two rows.
    let bytesPerRow: Int

    /// Bytes per captured pixel.
    static let bytesPerPixel = 4

    /// A view, or nil when the buffer is too small for the geometry.
    init?(bytes: UnsafeRawBufferPointer, width: Int, height: Int, bytesPerRow: Int) {
        guard width > 0, height > 0, bytesPerRow >= width * Self.bytesPerPixel,
              bytes.count >= bytesPerRow * (height - 1) + width * Self.bytesPerPixel else { return nil }
        self.bytes = bytes
        self.width = width
        self.height = height
        self.bytesPerRow = bytesPerRow
    }

    /// The whole frame as a rectangle.
    var bounds: RFBRect { RFBRect(x: 0, y: 0, width: width, height: height) }

    /// Byte offset of pixel (x, y).
    func offset(x: Int, y: Int) -> Int { y * bytesPerRow + x * Self.bytesPerPixel }

    /// Red, green and blue of pixel (x, y).
    func rgb(x: Int, y: Int) -> (red: UInt8, green: UInt8, blue: UInt8) {
        let base = offset(x: x, y: y)
        return (bytes[base + 2], bytes[base + 1], bytes[base])
    }
}

/// Converts BGRA pixels into the pixel values of one client format. Built
/// once per SetPixelFormat; each channel goes through a 256-entry table, so a
/// pixel costs three lookups.
struct RFBPixelConverter: Sendable {
    /// The client format this converter produces.
    let format: RFBPixelFormat
    private let redTable: [UInt32]
    private let greenTable: [UInt32]
    private let blueTable: [UInt32]
    /// True when the format is byte-for-byte the captured BGRA layout.
    private let isCaptureLayout: Bool

    /// A converter for `format`. Throws when the format is refused (see
    /// `RFBPixelFormat.validate`).
    init(format: RFBPixelFormat) throws {
        try format.validate()
        self.format = format
        redTable = Self.table(max: format.redMax, shift: format.redShift)
        greenTable = Self.table(max: format.greenMax, shift: format.greenShift)
        blueTable = Self.table(max: format.blueMax, shift: format.blueShift)
        isCaptureLayout = format.bitsPerPixel == 32 && !format.bigEndian
            && format.redMax == 255 && format.greenMax == 255 && format.blueMax == 255
            && format.redShift == 16 && format.greenShift == 8 && format.blueShift == 0
    }

    /// Each 8-bit channel value scaled to 0...max (rounded) and shifted.
    private static func table(max maxValue: UInt16, shift: UInt8) -> [UInt32] {
        (0...255).map { component in
            let scaled = (UInt32(component) * UInt32(maxValue) + 127) / 255
            return scaled << UInt32(shift)
        }
    }

    /// The pixel value for an 8-bit-per-channel colour.
    func value(red: UInt8, green: UInt8, blue: UInt8) -> UInt32 {
        redTable[Int(red)] | greenTable[Int(green)] | blueTable[Int(blue)]
    }

    /// The pixel value of frame pixel (x, y).
    func value(of frame: RFBFrameView, x: Int, y: Int) -> UInt32 {
        let base = frame.offset(x: x, y: y)
        return blueTable[Int(frame.bytes[base])] | greenTable[Int(frame.bytes[base + 1])]
            | redTable[Int(frame.bytes[base + 2])]
    }

    /// Append one pixel value as `bytesPerPixel` bytes in the format's byte order.
    func append(_ value: UInt32, to out: inout [UInt8]) {
        switch format.bitsPerPixel {
        case 8:
            out.append(UInt8(truncatingIfNeeded: value))
        case 16:
            let high = UInt8(truncatingIfNeeded: value >> 8)
            let low = UInt8(truncatingIfNeeded: value)
            if format.bigEndian { out.append(high); out.append(low) } else { out.append(low); out.append(high) }
        default:
            if format.bigEndian {
                out.appendU32(value)
            } else {
                out.append(UInt8(truncatingIfNeeded: value))
                out.append(UInt8(truncatingIfNeeded: value >> 8))
                out.append(UInt8(truncatingIfNeeded: value >> 16))
                out.append(UInt8(truncatingIfNeeded: value >> 24))
            }
        }
    }

    /// Append the pixels of `rect` (already inside the frame) in scanline
    /// order: the body of a Raw rectangle.
    func appendPixels(of frame: RFBFrameView, in rect: RFBRect, to out: inout [UInt8]) {
        out.reserveCapacity(out.count + rect.width * rect.height * format.bytesPerPixel)
        if isCaptureLayout {
            let rowBytes = rect.width * RFBFrameView.bytesPerPixel
            for row in rect.y..<(rect.y + rect.height) {
                let start = frame.offset(x: rect.x, y: row)
                out.append(contentsOf: frame.bytes[start..<(start + rowBytes)])
            }
            return
        }
        for row in rect.y..<(rect.y + rect.height) {
            for column in rect.x..<(rect.x + rect.width) {
                append(value(of: frame, x: column, y: row), to: &out)
            }
        }
    }

    /// The pixel values of `rect` (already inside the frame) in scanline order.
    func values(of frame: RFBFrameView, in rect: RFBRect) -> [UInt32] {
        var values: [UInt32] = []
        values.reserveCapacity(rect.width * rect.height)
        for row in rect.y..<(rect.y + rect.height) {
            for column in rect.x..<(rect.x + rect.width) {
                values.append(value(of: frame, x: column, y: row))
            }
        }
        return values
    }
}
