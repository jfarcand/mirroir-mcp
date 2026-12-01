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
// ABOUTME: RFB wire primitives: big-endian writers, a bounds-checked reader, the rectangle type and the protocol errors.
// ABOUTME: Every multi-byte RFB integer outside pixel values is big endian (RFC 6143 section 7); these helpers are the one place that says so.

import Foundation

/// Why RFB bytes were refused. Every parse and handshake failure is one of
/// these, so the connection owner can log the reason and close.
enum RFBProtocolError: Error, Equatable, Sendable {
    /// The 12-byte ProtocolVersion message was not `RFB xxx.yyy\n`, or named a
    /// version this server does not speak.
    case malformedProtocolVersion
    /// A client-to-server message type this server does not implement. RFB
    /// messages carry no length, so an unknown type cannot be skipped.
    case unknownClientMessage(type: UInt8)
    /// A length field exceeds the cap this server accepts for that message.
    case oversizedMessage(type: UInt8, length: Int, limit: Int)
    /// A PIXEL_FORMAT this server cannot produce.
    case unsupportedPixelFormat(reason: String)
}

/// A rectangle in framebuffer pixels. RFB carries each field as a U16; values
/// stay `Int` here so clipping arithmetic cannot overflow.
struct RFBRect: Equatable, Hashable, Sendable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int

    /// The part of this rectangle inside a `width` x `height` framebuffer, or
    /// nil when nothing of it is inside. RFC 6143 7.5.3: a request partly
    /// outside the framebuffer is cropped.
    func clipped(toWidth frameWidth: Int, height frameHeight: Int) -> RFBRect? {
        let left = max(0, x)
        let top = max(0, y)
        let right = min(frameWidth, x + width)
        let bottom = min(frameHeight, y + height)
        guard right > left, bottom > top else { return nil }
        return RFBRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// The rectangle with no area that pseudo-encodings such as DesktopName use.
    static let zero = RFBRect(x: 0, y: 0, width: 0, height: 0)
}

/// Big-endian appenders for building RFB messages.
extension Array where Element == UInt8 {
    /// Append one byte.
    mutating func appendU8(_ value: UInt8) {
        append(value)
    }

    /// Append a U16 in network (big-endian) order.
    mutating func appendU16(_ value: UInt16) {
        append(UInt8(truncatingIfNeeded: value >> 8))
        append(UInt8(truncatingIfNeeded: value))
    }

    /// Append a U32 in network (big-endian) order.
    mutating func appendU32(_ value: UInt32) {
        append(UInt8(truncatingIfNeeded: value >> 24))
        append(UInt8(truncatingIfNeeded: value >> 16))
        append(UInt8(truncatingIfNeeded: value >> 8))
        append(UInt8(truncatingIfNeeded: value))
    }

    /// Append an S32 (encoding numbers) in network order, two's complement.
    mutating func appendS32(_ value: Int32) {
        appendU32(UInt32(bitPattern: value))
    }

    /// Append `count` zero padding bytes.
    mutating func appendPadding(_ count: Int) {
        append(contentsOf: repeatElement(0, count: count))
    }

    /// Append a U16 field from an `Int` already known to fit; values outside
    /// 0...65535 are clamped so a caller bug cannot wrap a coordinate.
    mutating func appendU16(clamping value: Int) {
        appendU16(UInt16(clamping: value))
    }
}

/// Reads big-endian fields from a byte array at a moving offset. Every read
/// is bounds-checked and returns nil past the end, which the stream parsers
/// treat as "wait for more bytes".
struct RFBByteReader {
    private let bytes: [UInt8]
    /// Index of the next unread byte.
    private(set) var offset: Int

    /// A reader over `bytes` starting at `offset`.
    init(_ bytes: [UInt8], offset: Int = 0) {
        self.bytes = bytes
        self.offset = offset
    }

    /// Bytes left to read.
    var remaining: Int { bytes.count - offset }

    /// Read one byte.
    mutating func u8() -> UInt8? {
        guard remaining >= 1 else { return nil }
        defer { offset += 1 }
        return bytes[offset]
    }

    /// Read a big-endian U16.
    mutating func u16() -> UInt16? {
        guard remaining >= 2 else { return nil }
        defer { offset += 2 }
        return UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
    }

    /// Read a big-endian U32.
    mutating func u32() -> UInt32? {
        guard remaining >= 4 else { return nil }
        defer { offset += 4 }
        return UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
            | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
    }

    /// Read a big-endian S32.
    mutating func s32() -> Int32? {
        u32().map { Int32(bitPattern: $0) }
    }

    /// Read `count` raw bytes.
    mutating func bytes(_ count: Int) -> [UInt8]? {
        guard count >= 0, remaining >= count else { return nil }
        defer { offset += count }
        return Array(bytes[offset..<(offset + count)])
    }

    /// Skip `count` padding bytes.
    mutating func skip(_ count: Int) -> Bool {
        guard remaining >= count else { return false }
        offset += count
        return true
    }
}

/// ISO 8859-1 conversion for cut text, which RFC 6143 7.5.6 and 7.6.4 define
/// as Latin-1 with bare linefeeds.
enum RFBLatin1 {
    /// The byte used for a character Latin-1 cannot carry.
    static let replacement: UInt8 = 0x3F

    /// Decode Latin-1 bytes: every byte is the Unicode scalar of the same value.
    static func decode(_ bytes: [UInt8]) -> String {
        String(String.UnicodeScalarView(bytes.map { Unicode.Scalar($0) }))
    }

    /// Encode text as Latin-1, replacing characters above U+00FF with `?` and
    /// CRLF or lone CR line ends with LF.
    static func encode(_ text: String) -> [UInt8] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return normalized.unicodeScalars.map { scalar in
            scalar.value <= 0xFF ? UInt8(scalar.value) : replacement
        }
    }
}
