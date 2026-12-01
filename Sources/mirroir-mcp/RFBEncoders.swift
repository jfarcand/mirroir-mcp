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
// ABOUTME: Encodes dirty rectangles of a BGRA frame for one client: Raw, Hextile, or Tight in its JpegCompression form.
// ABOUTME: Picks the client's preferred implemented encoding, splits Tight rects wider than 2048 px, and falls back to Raw-family encodings.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Raw encoding: the pixels in scanline order in the client's format.
enum RFBRawEncoder {
    /// The Raw body for `rect`, which must lie inside the frame.
    static func encode(_ frame: RFBFrameView, rect: RFBRect, converter: RFBPixelConverter) -> [UInt8] {
        var out: [UInt8] = []
        converter.appendPixels(of: frame, in: rect, to: &out)
        return out
    }
}

/// Why a Tight JPEG rectangle could not be produced; the dispatcher then
/// sends the rectangle with Hextile or Raw.
enum RFBTightJPEGError: Error, Equatable, Sendable {
    /// JpegCompression needs 16 or 32 bits per pixel (rfbproto, Tight Encoding).
    case unsupportedDepth(bitsPerPixel: UInt8)
    /// Tight rectangles are at most 2048 pixels wide.
    case tooWide(width: Int)
    /// ImageIO produced no JPEG.
    case jpegEncodingFailed
    /// The JPEG exceeds the 22-bit compact length.
    case tooLarge(bytes: Int)
}

/// Tight encoding, JpegCompression only: compression-control 0x90, the
/// compact length, then a JFIF stream. Used only for clients that listed both
/// Tight and a JPEG quality level.
enum RFBTightJPEGEncoder {
    /// Widest Tight rectangle (rfbproto).
    static let maxWidth = 2048
    /// compression-control for JpegCompression: bits 7-4 = 1001, no stream resets.
    static let jpegControl: UInt8 = 0x90
    /// Largest length the 1-3 byte compact form can carry.
    static let maxCompactLength = 4_194_303
    /// ImageIO quality for JPEG levels 0 (lowest) to 9 (highest).
    static let qualityForLevel: [Double] = [0.10, 0.20, 0.30, 0.40, 0.50, 0.60, 0.70, 0.80, 0.88, 0.95]

    /// The Tight body for `rect` (inside the frame, at most 2048 wide).
    static func encode(_ frame: RFBFrameView, rect: RFBRect, format: RFBPixelFormat,
                       qualityLevel: Int) throws -> [UInt8] {
        guard format.bitsPerPixel == 16 || format.bitsPerPixel == 32 else {
            throw RFBTightJPEGError.unsupportedDepth(bitsPerPixel: format.bitsPerPixel)
        }
        guard rect.width <= maxWidth else { throw RFBTightJPEGError.tooWide(width: rect.width) }
        let level = min(max(qualityLevel, 0), qualityForLevel.count - 1)
        let jpeg = try jpegData(frame, rect: rect, quality: qualityForLevel[level])
        guard jpeg.count <= maxCompactLength else { throw RFBTightJPEGError.tooLarge(bytes: jpeg.count) }
        var out: [UInt8] = [jpegControl]
        out.append(contentsOf: compactLength(jpeg.count))
        out.append(contentsOf: jpeg)
        return out
    }

    /// The Tight compact length: 7 bits per byte, low bits first, the high
    /// bit marking a continuation; the third byte carries 8 bits.
    static func compactLength(_ length: Int) -> [UInt8] {
        if length < 0x80 { return [UInt8(length)] }
        if length < 0x4000 { return [UInt8(length & 0x7F | 0x80), UInt8(length >> 7)] }
        return [UInt8(length & 0x7F | 0x80), UInt8(length >> 7 & 0x7F | 0x80), UInt8(truncatingIfNeeded: length >> 14)]
    }

    /// A baseline JFIF of the rectangle, from ImageIO.
    static func jpegData(_ frame: RFBFrameView, rect: RFBRect, quality: Double) throws -> [UInt8] {
        let rowBytes = rect.width * RFBFrameView.bytesPerPixel
        var pixels = Data(capacity: rowBytes * rect.height)
        for row in rect.y..<(rect.y + rect.height) {
            let start = frame.offset(x: rect.x, y: row)
            pixels.append(contentsOf: frame.bytes[start..<(start + rowBytes)])
        }
        let bitmapInfo = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue
            | CGImageAlphaInfo.noneSkipFirst.rawValue)
        guard let provider = CGDataProvider(data: pixels as CFData),
              let colourSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: rect.width, height: rect.height, bitsPerComponent: 8,
                                  bitsPerPixel: 32, bytesPerRow: rowBytes, space: colourSpace,
                                  bitmapInfo: bitmapInfo, provider: provider, decode: nil,
                                  shouldInterpolate: false, intent: .defaultIntent) else {
            throw RFBTightJPEGError.jpegEncodingFailed
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw RFBTightJPEGError.jpegEncodingFailed
        }
        let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else { throw RFBTightJPEGError.jpegEncodingFailed }
        return [UInt8](output as Data)
    }
}

/// Encodes a frame's dirty rectangles in one client's format and encoding.
enum RFBRectEncoder {
    /// The rectangles for one FramebufferUpdate covering `dirtyRects`.
    ///
    /// Rects are clipped to the frame (empty ones dropped). The encoding is
    /// the client's first implemented preference; Tight JPEG rects wider than
    /// 2048 px are split into columns, and a rect Tight cannot carry (8 bpp,
    /// an ImageIO failure, an oversized JPEG) goes out as Hextile or Raw,
    /// whichever the client listed first.
    static func encode(_ frame: RFBFrameView, dirtyRects: [RFBRect], converter: RFBPixelConverter,
                       capabilities: RFBClientCapabilities) -> [RFBEncodedRect] {
        var rects: [RFBEncodedRect] = []
        for dirty in dirtyRects {
            guard let rect = dirty.clipped(toWidth: frame.width, height: frame.height) else { continue }
            rects.append(contentsOf: encode(frame, rect: rect, converter: converter, capabilities: capabilities))
        }
        return rects
    }

    private static func encode(_ frame: RFBFrameView, rect: RFBRect, converter: RFBPixelConverter,
                               capabilities: RFBClientCapabilities) -> [RFBEncodedRect] {
        if capabilities.preferredPixelEncoding == RFBEncoding.tight, let quality = capabilities.jpegQuality {
            var columns: [RFBEncodedRect] = []
            for columnX in stride(from: rect.x, to: rect.x + rect.width, by: RFBTightJPEGEncoder.maxWidth) {
                let column = RFBRect(x: columnX, y: rect.y,
                                     width: min(RFBTightJPEGEncoder.maxWidth, rect.x + rect.width - columnX),
                                     height: rect.height)
                if let body = try? RFBTightJPEGEncoder.encode(frame, rect: column, format: converter.format,
                                                              qualityLevel: quality) {
                    columns.append(RFBEncodedRect(rect: column, encoding: RFBEncoding.tight, payload: body))
                } else {
                    columns.append(lossless(frame, rect: column, converter: converter, capabilities: capabilities))
                }
            }
            return columns
        }
        return [lossless(frame, rect: rect, converter: converter, capabilities: capabilities)]
    }

    /// Hextile or Raw, whichever the client listed first; Raw when neither.
    private static func lossless(_ frame: RFBFrameView, rect: RFBRect, converter: RFBPixelConverter,
                                 capabilities: RFBClientCapabilities) -> RFBEncodedRect {
        let choice = capabilities.pixelEncodings.first {
            $0 == RFBEncoding.hextile || $0 == RFBEncoding.raw
        } ?? RFBEncoding.raw
        if choice == RFBEncoding.hextile {
            return RFBEncodedRect(rect: rect, encoding: RFBEncoding.hextile,
                                  payload: RFBHextileEncoder.encode(frame, rect: rect, converter: converter))
        }
        return RFBEncodedRect(rect: rect, encoding: RFBEncoding.raw,
                              payload: RFBRawEncoder.encode(frame, rect: rect, converter: converter))
    }
}
