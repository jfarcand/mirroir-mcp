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
// ABOUTME: RFB handshake and server-to-client messages: ProtocolVersion, security lists and results, ServerInit, FramebufferUpdate, Bell, ServerCutText.
// ABOUTME: Layouts follow RFC 6143 and the community rfbproto spec (github.com/rfbproto/rfbproto, rfbproto.rst).

import Foundation

/// The RFB protocol versions this server speaks.
enum RFBProtocolVersion: Int, Comparable, Sendable {
    /// RFB 3.3: the server picks the security type and sends it as a U32.
    case v3_3 = 3
    /// RFB 3.7: security type list, no reason string on SecurityResult failure.
    case v3_7 = 7
    /// RFB 3.8: security type list, reason string on SecurityResult failure.
    case v3_8 = 8

    /// Bytes a ProtocolVersion message takes.
    static let wireLength = 12

    /// The 12-byte message announcing this version, e.g. `RFB 003.008\n`.
    var message: [UInt8] {
        Array(String(format: "RFB 003.%03d\n", rawValue).utf8)
    }

    /// The version to use for a client's ProtocolVersion message.
    ///
    /// The message must be exactly `RFB xxx.yyy\n` with decimal digits and
    /// major 3. Minor 3 to 6 are 3.3 (rfbproto: "3.5 was wrongly reported by
    /// some clients, but this should be interpreted by all servers as 3.3"),
    /// 7 is 3.7, and 8 or above is 3.8, the highest this server offers
    /// (Apple's clients answer `003.889` to servers that offer it).
    static func negotiate(clientMessage bytes: [UInt8]) throws -> RFBProtocolVersion {
        let prefix = Array("RFB ".utf8)
        guard bytes.count == wireLength, Array(bytes[0..<4]) == prefix,
              bytes[7] == UInt8(ascii: "."), bytes[11] == UInt8(ascii: "\n"),
              let major = decimal(bytes[4..<7]), let minor = decimal(bytes[8..<11]),
              major == 3, minor >= 3 else {
            throw RFBProtocolError.malformedProtocolVersion
        }
        switch minor {
        case 3...6: return .v3_3
        case 7: return .v3_7
        default: return .v3_8
        }
    }

    private static func decimal(_ digits: ArraySlice<UInt8>) -> Int? {
        var value = 0
        for digit in digits {
            guard digit >= UInt8(ascii: "0"), digit <= UInt8(ascii: "9") else { return nil }
            value = value * 10 + Int(digit - UInt8(ascii: "0"))
        }
        return value
    }

    static func < (lhs: RFBProtocolVersion, rhs: RFBProtocolVersion) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// RFB security types this server knows. None (1) is deliberately absent:
/// it cannot be offered or accepted, so no connection is ever unauthenticated.
enum RFBSecurityType: UInt8, Sendable {
    /// 0: connection failed; a reason string follows.
    case invalid = 0
    /// 2: VNC Authentication (DES challenge-response), for native VNC clients.
    case vncAuthentication = 2
    /// mirroir's own type for the token-authenticated WebSocket path: the
    /// client proved itself with the serve token in the HTTP upgrade, so the
    /// RFB layer sends SecurityResult OK straight away with no further data.
    ///
    /// RFB has no private-use range. 77 is unassigned in both lists that
    /// define the space: the IANA registry (37-127 Unassigned) and rfbproto's
    /// tables (which add only MSLogonII at 113 in that span). Only mirroir's
    /// browser client selects it, and only over an authenticated socket.
    case mirroirToken = 77
}

/// The SecurityResult status word (RFC 6143 7.1.3).
enum RFBSecurityResult: UInt32, Sendable {
    /// Authentication succeeded.
    case ok = 0
    /// Authentication failed.
    case failed = 1
}

/// Server-side handshake messages.
enum RFBHandshakeMessage {
    /// The 3.7+ security type list: U8 count, then the types.
    static func securityTypes(_ types: [RFBSecurityType]) -> [UInt8] {
        var out: [UInt8] = [UInt8(clamping: types.count)]
        out.append(contentsOf: types.map(\.rawValue))
        return out
    }

    /// The 3.3 security word: the type the server chose, as a U32.
    static func securityType33(_ type: RFBSecurityType) -> [UInt8] {
        var out: [UInt8] = []
        out.appendU32(UInt32(type.rawValue))
        return out
    }

    /// A refused connection before security negotiation: for 3.7+ a zero
    /// count, for 3.3 a zero U32, then the U32 reason length and reason.
    static func connectionFailed(version: RFBProtocolVersion, reason: String) -> [UInt8] {
        var out: [UInt8] = []
        if version == .v3_3 {
            out.appendU32(0)
        } else {
            out.appendU8(0)
        }
        appendString(reason, to: &out)
        return out
    }

    /// SecurityResult. A failure carries the reason string only from 3.8 on;
    /// 3.3 and 3.7 clients get the bare status word before the close.
    static func securityResult(_ result: RFBSecurityResult, version: RFBProtocolVersion,
                               reason: String) -> [UInt8] {
        var out: [UInt8] = []
        out.appendU32(result.rawValue)
        if result == .failed, version >= .v3_8 {
            appendString(reason, to: &out)
        }
        return out
    }

    /// A U32 length followed by the UTF-8 bytes.
    static func appendString(_ text: String, to out: inout [UInt8]) {
        let bytes = Array(text.utf8)
        out.appendU32(UInt32(clamping: bytes.count))
        out.append(contentsOf: bytes)
    }
}

/// ServerInit: framebuffer size, the server's natural pixel format and the
/// desktop name (UTF-8, as rfbproto recommends).
struct RFBServerInit: Equatable, Sendable {
    /// Framebuffer width in pixels.
    var width: Int
    /// Framebuffer height in pixels.
    var height: Int
    /// The format pixels are sent in until the client sends SetPixelFormat.
    var pixelFormat: RFBPixelFormat
    /// The desktop name shown in the client's title bar.
    var name: String

    /// The wire bytes.
    func serialized() -> [UInt8] {
        var out: [UInt8] = []
        out.appendU16(clamping: width)
        out.appendU16(clamping: height)
        out.append(contentsOf: pixelFormat.serialized())
        RFBHandshakeMessage.appendString(name, to: &out)
        return out
    }
}

/// Server-to-client message types (RFC 6143 7.6).
enum RFBServerMessageType: UInt8, Sendable {
    /// Rectangles of pixel data or pseudo-rectangles.
    case framebufferUpdate = 0
    /// Ring the client's bell.
    case bell = 2
    /// New text in the server's cut buffer.
    case serverCutText = 3
}

/// One rectangle of a FramebufferUpdate: header fields plus the encoded
/// payload that follows the 12-byte header.
struct RFBEncodedRect: Equatable, Sendable {
    /// Position and size (for pseudo-encodings, whatever the encoding defines).
    let rect: RFBRect
    /// The S32 encoding number.
    let encoding: Int32
    /// The bytes after the rectangle header.
    let payload: [UInt8]

    /// Append the 12-byte header and the payload.
    func append(to out: inout [UInt8]) {
        out.appendU16(clamping: rect.x)
        out.appendU16(clamping: rect.y)
        out.appendU16(clamping: rect.width)
        out.appendU16(clamping: rect.height)
        out.appendS32(encoding)
        out.append(contentsOf: payload)
    }
}

/// Builders for server-to-client messages.
enum RFBServerMessage {
    /// The most rectangles one FramebufferUpdate can count (U16).
    static let maxRectsPerUpdate = Int(UInt16.max)

    /// FramebufferUpdate messages carrying `rects` in order. More rectangles
    /// than a U16 can count are split across consecutive updates.
    static func framebufferUpdates(_ rects: [RFBEncodedRect]) -> [[UInt8]] {
        guard !rects.isEmpty else { return [framebufferUpdate([])] }
        return stride(from: 0, to: rects.count, by: maxRectsPerUpdate).map { start in
            framebufferUpdate(Array(rects[start..<min(rects.count, start + maxRectsPerUpdate)]))
        }
    }

    /// One FramebufferUpdate: type 0, padding, U16 count, then each rectangle.
    /// The caller keeps `rects.count` within `maxRectsPerUpdate`.
    static func framebufferUpdate(_ rects: [RFBEncodedRect]) -> [UInt8] {
        var out: [UInt8] = [RFBServerMessageType.framebufferUpdate.rawValue, 0]
        out.appendU16(UInt16(clamping: rects.count))
        for rect in rects { rect.append(to: &out) }
        return out
    }

    /// Bell: the single type byte.
    static func bell() -> [UInt8] {
        [RFBServerMessageType.bell.rawValue]
    }

    /// ServerCutText: type 3, 3 padding bytes, U32 length, Latin-1 text.
    static func serverCutText(_ text: String) -> [UInt8] {
        let latin1 = RFBLatin1.encode(text)
        var out: [UInt8] = [RFBServerMessageType.serverCutText.rawValue]
        out.appendPadding(3)
        out.appendU32(UInt32(clamping: latin1.count))
        out.append(contentsOf: latin1)
        return out
    }
}
