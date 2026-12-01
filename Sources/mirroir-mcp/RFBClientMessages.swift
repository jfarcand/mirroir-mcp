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
// ABOUTME: RFB client-to-server messages and an incremental parser that takes bytes in arbitrary chunks.
// ABOUTME: Covers SetPixelFormat, SetEncodings, FramebufferUpdateRequest, KeyEvent, PointerEvent, ClientCutText and SetDesktopSize.

import Foundation

/// A SCREEN of ExtendedDesktopSize and SetDesktopSize: 16 bytes on the wire.
struct RFBScreen: Equatable, Sendable {
    /// Arbitrary id the server assigns and the client preserves.
    var id: UInt32
    /// Position and size of the screen inside the framebuffer.
    var rect: RFBRect
    /// Flags, preserved untouched by clients.
    var flags: UInt32

    /// Bytes a SCREEN takes on the wire.
    static let wireLength = 16

    /// Append the wire bytes.
    func append(to out: inout [UInt8]) {
        out.appendU32(id)
        out.appendU16(clamping: rect.x)
        out.appendU16(clamping: rect.y)
        out.appendU16(clamping: rect.width)
        out.appendU16(clamping: rect.height)
        out.appendU32(flags)
    }

    /// Read one SCREEN, or nil when fewer than 16 bytes remain.
    static func read(from reader: inout RFBByteReader) -> RFBScreen? {
        guard reader.remaining >= wireLength, let id = reader.u32(),
              let x = reader.u16(), let y = reader.u16(), let width = reader.u16(), let height = reader.u16(),
              let flags = reader.u32() else { return nil }
        return RFBScreen(id: id, rect: RFBRect(x: Int(x), y: Int(y), width: Int(width), height: Int(height)),
                         flags: flags)
    }
}

/// A message from an RFB client after the handshake.
enum RFBClientMessage: Equatable, Sendable {
    /// 0: send pixels in this format from now on.
    case setPixelFormat(RFBPixelFormat)
    /// 2: encodings and pseudo-encodings the client supports, preferred first.
    case setEncodings([Int32])
    /// 3: the client wants `rect`; `incremental` false means resend it whole.
    case framebufferUpdateRequest(incremental: Bool, rect: RFBRect)
    /// 4: a key went down or up; `keysym` is an X11 keysym.
    case keyEvent(down: Bool, keysym: UInt32)
    /// 5: pointer at (x, y) with buttons 1-8 in bits 0-7 of `buttonMask`.
    case pointerEvent(buttonMask: UInt8, x: Int, y: Int)
    /// 6: new Latin-1 text in the client's cut buffer.
    case clientCutText(String)
    /// 251: the client asks for a framebuffer size and screen layout. Only
    /// sent after an ExtendedDesktopSize rectangle; the server must answer it.
    case setDesktopSize(width: Int, height: Int, screens: [RFBScreen])

    /// The wire bytes, as a client sends them.
    func serialized() -> [UInt8] {
        var out: [UInt8] = []
        switch self {
        case .setPixelFormat(let format):
            out.appendU8(RFBClientMessageType.setPixelFormat.rawValue)
            out.appendPadding(3)
            out.append(contentsOf: format.serialized())
        case .setEncodings(let encodings):
            out.appendU8(RFBClientMessageType.setEncodings.rawValue)
            out.appendPadding(1)
            out.appendU16(UInt16(clamping: encodings.count))
            for encoding in encodings { out.appendS32(encoding) }
        case .framebufferUpdateRequest(let incremental, let rect):
            out.appendU8(RFBClientMessageType.framebufferUpdateRequest.rawValue)
            out.appendU8(incremental ? 1 : 0)
            out.appendU16(clamping: rect.x)
            out.appendU16(clamping: rect.y)
            out.appendU16(clamping: rect.width)
            out.appendU16(clamping: rect.height)
        case .keyEvent(let down, let keysym):
            out.appendU8(RFBClientMessageType.keyEvent.rawValue)
            out.appendU8(down ? 1 : 0)
            out.appendPadding(2)
            out.appendU32(keysym)
        case .pointerEvent(let buttonMask, let x, let y):
            out.appendU8(RFBClientMessageType.pointerEvent.rawValue)
            out.appendU8(buttonMask)
            out.appendU16(clamping: x)
            out.appendU16(clamping: y)
        case .clientCutText(let text):
            let latin1 = RFBLatin1.encode(text)
            out.appendU8(RFBClientMessageType.clientCutText.rawValue)
            out.appendPadding(3)
            out.appendU32(UInt32(clamping: latin1.count))
            out.append(contentsOf: latin1)
        case .setDesktopSize(let width, let height, let screens):
            out.appendU8(RFBClientMessageType.setDesktopSize.rawValue)
            out.appendPadding(1)
            out.appendU16(clamping: width)
            out.appendU16(clamping: height)
            out.appendU8(UInt8(clamping: screens.count))
            out.appendPadding(1)
            for screen in screens { screen.append(to: &out) }
        }
        return out
    }
}

/// Client-to-server message type numbers this server implements.
enum RFBClientMessageType: UInt8, Sendable {
    /// SetPixelFormat.
    case setPixelFormat = 0
    /// SetEncodings.
    case setEncodings = 2
    /// FramebufferUpdateRequest.
    case framebufferUpdateRequest = 3
    /// KeyEvent.
    case keyEvent = 4
    /// PointerEvent.
    case pointerEvent = 5
    /// ClientCutText.
    case clientCutText = 6
    /// SetDesktopSize (ExtendedDesktopSize extension).
    case setDesktopSize = 251
}

/// Turns a byte stream into client messages. Bytes arrive in whatever chunks
/// the transport delivers; `append` buffers them and `next` returns a message
/// only once all of its bytes are in, so a message split across reads (down to
/// one byte at a time) parses the same as one read whole.
///
/// Length fields are capped before any buffering for their payload, and an
/// unknown message type is an error: RFB messages carry no generic length, so
/// the stream cannot resynchronise past one.
struct RFBClientMessageParser {
    /// Longest ClientCutText accepted, in bytes. A length with the top bit
    /// set is the Extended Clipboard form, which this server never advertises,
    /// so it is refused by the same cap.
    static let maxCutTextLength = 1 << 20
    /// Most encodings one SetEncodings may list.
    static let maxEncodings = 1_024
    /// Consumed bytes kept before the buffer is compacted.
    private static let compactThreshold = 4_096

    private var buffer: [UInt8] = []
    private var start = 0

    /// An empty parser.
    init() {}

    /// Bytes received but not yet returned as a message.
    var bufferedByteCount: Int { buffer.count - start }

    /// Add received bytes.
    mutating func append<Bytes: Sequence>(_ bytes: Bytes) where Bytes.Element == UInt8 {
        buffer.append(contentsOf: bytes)
    }

    /// The next complete message, nil when more bytes are needed, or a throw
    /// for a stream that cannot be valid RFB.
    mutating func next() throws -> RFBClientMessage? {
        var reader = RFBByteReader(buffer, offset: start)
        guard let message = try Self.parse(&reader) else { return nil }
        start = reader.offset
        if start >= Self.compactThreshold || start == buffer.count {
            buffer.removeFirst(start)
            start = 0
        }
        return message
    }

    /// Parse one message at the reader's offset; nil when it is incomplete.
    private static func parse(_ reader: inout RFBByteReader) throws -> RFBClientMessage? {
        guard let typeByte = reader.u8() else { return nil }
        guard let type = RFBClientMessageType(rawValue: typeByte) else {
            throw RFBProtocolError.unknownClientMessage(type: typeByte)
        }
        switch type {
        case .setPixelFormat:
            guard reader.skip(3), let format = RFBPixelFormat.read(from: &reader) else { return nil }
            return .setPixelFormat(format)
        case .setEncodings:
            return try parseSetEncodings(&reader)
        case .framebufferUpdateRequest:
            guard let incremental = reader.u8(), let x = reader.u16(), let y = reader.u16(),
                  let width = reader.u16(), let height = reader.u16() else { return nil }
            return .framebufferUpdateRequest(
                incremental: incremental != 0,
                rect: RFBRect(x: Int(x), y: Int(y), width: Int(width), height: Int(height)))
        case .keyEvent:
            guard let down = reader.u8(), reader.skip(2), let keysym = reader.u32() else { return nil }
            return .keyEvent(down: down != 0, keysym: keysym)
        case .pointerEvent:
            guard let mask = reader.u8(), let x = reader.u16(), let y = reader.u16() else { return nil }
            return .pointerEvent(buttonMask: mask, x: Int(x), y: Int(y))
        case .clientCutText:
            return try parseCutText(&reader)
        case .setDesktopSize:
            return parseSetDesktopSize(&reader)
        }
    }

    private static func parseSetEncodings(_ reader: inout RFBByteReader) throws -> RFBClientMessage? {
        guard reader.skip(1), let count = reader.u16() else { return nil }
        guard Int(count) <= maxEncodings else {
            throw RFBProtocolError.oversizedMessage(
                type: RFBClientMessageType.setEncodings.rawValue, length: Int(count), limit: maxEncodings)
        }
        var encodings: [Int32] = []
        encodings.reserveCapacity(Int(count))
        for _ in 0..<count {
            guard let encoding = reader.s32() else { return nil }
            encodings.append(encoding)
        }
        return .setEncodings(encodings)
    }

    private static func parseCutText(_ reader: inout RFBByteReader) throws -> RFBClientMessage? {
        guard reader.skip(3), let length = reader.u32() else { return nil }
        guard length <= UInt32(maxCutTextLength) else {
            throw RFBProtocolError.oversizedMessage(
                type: RFBClientMessageType.clientCutText.rawValue,
                length: Int(length), limit: maxCutTextLength)
        }
        guard let text = reader.bytes(Int(length)) else { return nil }
        return .clientCutText(RFBLatin1.decode(text))
    }

    private static func parseSetDesktopSize(_ reader: inout RFBByteReader) -> RFBClientMessage? {
        guard reader.skip(1), let width = reader.u16(), let height = reader.u16(),
              let count = reader.u8(), reader.skip(1) else { return nil }
        var screens: [RFBScreen] = []
        for _ in 0..<count {
            guard let screen = RFBScreen.read(from: &reader) else { return nil }
            screens.append(screen)
        }
        return .setDesktopSize(width: Int(width), height: Int(height), screens: screens)
    }
}
