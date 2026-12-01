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
// ABOUTME: RFB encoding numbers, what a client's SetEncodings list enables, and the pseudo-rectangles this server sends.
// ABOUTME: DesktopSize, ExtendedDesktopSize, DesktopName, LastRect, the Open H.264 rect, and mirroir's private status pseudo-encoding.

import Foundation

/// Encoding numbers, each checked against the "Encodings" and
/// "Pseudo-encodings" tables of rfbproto.rst and the IANA RFB registry.
enum RFBEncoding {
    /// Raw pixel data; every client supports it.
    static let raw: Int32 = 0
    /// Hextile: 16x16 tiles, raw or background plus subrectangles.
    static let hextile: Int32 = 5
    /// Tight; this server sends only its JpegCompression form.
    static let tight: Int32 = 7
    /// Open H.264: a length, flags, then whole Annex-B frames.
    static let openH264: Int32 = 50
    /// JPEG quality -23 (highest, level 9) to -32 (lowest, level 0).
    static let jpegQualityHighest: Int32 = -23
    /// The lowest JPEG quality pseudo-encoding (level 0).
    static let jpegQualityLowest: Int32 = -32
    /// DesktopSize: a pseudo-rectangle whose size is the new framebuffer size.
    static let desktopSize: Int32 = -223
    /// LastRect: ends an update announced with 65535 rectangles.
    static let lastRect: Int32 = -224
    /// DesktopName: a zero rectangle followed by a U32 length and UTF-8 name.
    static let desktopName: Int32 = -307
    /// ExtendedDesktopSize: size plus screen layout; implies SetDesktopSize.
    static let extendedDesktopSize: Int32 = -308
    /// mirroir's status pseudo-encoding, advertised only by mirroir's browser
    /// client. RFB has no private range, so the number follows the vendor
    /// convention of four ASCII bytes (VMware `WMV`, Replit `RplA`): "mirs",
    /// 0x6D697273, which no row of the IANA registry or rfbproto covers.
    static let mirroirStatus: Int32 = 0x6D69_7273
}

/// What one client's SetEncodings list allows the server to send.
struct RFBClientCapabilities: Equatable, Sendable {
    /// The pixel encodings this server implements, in the client's order of
    /// preference. Tight appears only when a JPEG quality level was given,
    /// since that is the only Tight form sent.
    let pixelEncodings: [Int32]
    /// JPEG quality 0 (lowest) to 9 (highest), when the client sent one.
    let jpegQuality: Int?
    /// The client decodes Open H.264 rectangles.
    let openH264: Bool
    /// The client accepts DesktopSize.
    let desktopSize: Bool
    /// The client accepts ExtendedDesktopSize.
    let extendedDesktopSize: Bool
    /// The client accepts DesktopName.
    let desktopName: Bool
    /// The client accepts LastRect.
    let lastRect: Bool
    /// The client is mirroir's browser page and wants status pseudo-rects.
    let mirroirStatus: Bool

    /// Capabilities before any SetEncodings: Raw only.
    init() {
        self.init(encodings: [])
    }

    /// Capabilities from a SetEncodings list. When several JPEG quality
    /// levels are listed, the first wins, like the encoding preference.
    init(encodings: [Int32]) {
        let quality = encodings.first {
            (RFBEncoding.jpegQualityLowest...RFBEncoding.jpegQualityHighest).contains($0)
        }
        jpegQuality = quality.map { Int($0 - RFBEncoding.jpegQualityLowest) }
        var pixel: [Int32] = []
        for encoding in encodings where !pixel.contains(encoding) {
            switch encoding {
            case RFBEncoding.raw, RFBEncoding.hextile:
                pixel.append(encoding)
            case RFBEncoding.tight where quality != nil:
                pixel.append(encoding)
            default:
                break
            }
        }
        pixelEncodings = pixel
        openH264 = encodings.contains(RFBEncoding.openH264)
        desktopSize = encodings.contains(RFBEncoding.desktopSize)
        extendedDesktopSize = encodings.contains(RFBEncoding.extendedDesktopSize)
        desktopName = encodings.contains(RFBEncoding.desktopName)
        lastRect = encodings.contains(RFBEncoding.lastRect)
        mirroirStatus = encodings.contains(RFBEncoding.mirroirStatus)
    }

    /// The pixel encoding to use: the client's first implemented choice, or
    /// Raw, which RFC 6143 lets a server always send.
    var preferredPixelEncoding: Int32 {
        pixelEncodings.first ?? RFBEncoding.raw
    }

    /// True when the client can follow a framebuffer resize at all.
    var acceptsResize: Bool { desktopSize || extendedDesktopSize }
}

/// ExtendedDesktopSize x-position: why the layout changed.
enum RFBDesktopSizeReason: UInt16, Sendable {
    /// Changed on the server, or the answer to a non-incremental request.
    case server = 0
    /// The answer to this client's own SetDesktopSize.
    case thisClient = 1
    /// Another client's SetDesktopSize was applied.
    case otherClient = 2
}

/// ExtendedDesktopSize y-position: the outcome of a SetDesktopSize.
enum RFBDesktopSizeStatus: UInt16, Sendable {
    /// No error.
    case noError = 0
    /// Resize is administratively prohibited.
    case prohibited = 1
    /// Out of resources.
    case outOfResources = 2
    /// Invalid screen layout.
    case invalidLayout = 3
    /// Request forwarded; the result may follow later.
    case forwarded = 4
}

/// The Open H.264 flags word.
struct RFBH264Flags: OptionSet, Sendable {
    let rawValue: UInt32
    /// Bit 0: drop the decoder context for this rectangle and start a new one.
    static let resetContext = RFBH264Flags(rawValue: 1 << 0)
    /// Bit 1: drop every decoder context.
    static let resetAllContexts = RFBH264Flags(rawValue: 1 << 1)
}

/// mirroir's status, carried to the browser client by the private
/// pseudo-encoding as compact JSON.
struct RFBMirroirStatus: Codable, Equatable, Sendable {
    /// How a viewer press-and-drag reaches the phone.
    enum DragMode: String, Codable, Sendable {
        /// The drag borrows the host's focus through the HID path.
        case handback
        /// The drag is sent as a focus-free scroll gesture.
        case scroll
    }

    /// An agent's tool call holds the input loop; viewer input waits.
    var agentDriving: Bool
    /// A viewer drag has borrowed the host's front app and cursor.
    var hostFocusBorrowed: Bool
    /// The configured drag mode.
    var dragMode: DragMode
    /// iPhone Mirroring shows "Connection Paused": the frames are the paused
    /// screen and input does not reach the phone until someone resumes it.
    var paused: Bool
    /// Why the viewer's last input was refused (a permission, a guard, a
    /// resized window), cleared by the next input that runs; absent when none.
    var inputRefusal: String?
}

/// Builders for the pseudo-rectangles and the Open H.264 rectangle.
enum RFBPseudoRect {
    /// DesktopSize: the rectangle's size is the new framebuffer size; no data.
    static func desktopSize(width: Int, height: Int) -> RFBEncodedRect {
        RFBEncodedRect(rect: RFBRect(x: 0, y: 0, width: width, height: height),
                       encoding: RFBEncoding.desktopSize, payload: [])
    }

    /// ExtendedDesktopSize: x = reason, y = status, size = framebuffer size;
    /// data is U8 screen count, 3 padding bytes, then 16-byte SCREENs.
    static func extendedDesktopSize(reason: RFBDesktopSizeReason, status: RFBDesktopSizeStatus,
                                    width: Int, height: Int, screens: [RFBScreen]) -> RFBEncodedRect {
        var payload: [UInt8] = [UInt8(clamping: screens.count)]
        payload.appendPadding(3)
        for screen in screens { screen.append(to: &payload) }
        return RFBEncodedRect(
            rect: RFBRect(x: Int(reason.rawValue), y: Int(status.rawValue), width: width, height: height),
            encoding: RFBEncoding.extendedDesktopSize, payload: payload)
    }

    /// The single screen covering a `width` x `height` framebuffer.
    static func singleScreen(width: Int, height: Int) -> [RFBScreen] {
        [RFBScreen(id: 0, rect: RFBRect(x: 0, y: 0, width: width, height: height), flags: 0)]
    }

    /// The resize rectangle a client understands: ExtendedDesktopSize when it
    /// asked for it (rfbproto: a server must send only the extended form to a
    /// client asking for both), DesktopSize otherwise, nil when neither.
    static func resize(for capabilities: RFBClientCapabilities, width: Int, height: Int) -> RFBEncodedRect? {
        if capabilities.extendedDesktopSize {
            return extendedDesktopSize(reason: .server, status: .noError, width: width, height: height,
                                       screens: singleScreen(width: width, height: height))
        }
        if capabilities.desktopSize {
            return desktopSize(width: width, height: height)
        }
        return nil
    }

    /// The answer to a SetDesktopSize this server will not apply: the phone's
    /// size is not the viewer's to change. Reason 1, status 1; the size and
    /// layout are the current ones.
    static func desktopSizeRefusal(width: Int, height: Int) -> RFBEncodedRect {
        extendedDesktopSize(reason: .thisClient, status: .prohibited, width: width, height: height,
                            screens: singleScreen(width: width, height: height))
    }

    /// DesktopName: a zero rectangle, U32 length, UTF-8 name.
    static func desktopName(_ name: String) -> RFBEncodedRect {
        var payload: [UInt8] = []
        RFBHandshakeMessage.appendString(name, to: &payload)
        return RFBEncodedRect(rect: .zero, encoding: RFBEncoding.desktopName, payload: payload)
    }

    /// LastRect: a zero rectangle with no data.
    static func lastRect() -> RFBEncodedRect {
        RFBEncodedRect(rect: .zero, encoding: RFBEncoding.lastRect, payload: [])
    }

    /// mirroir status: a zero rectangle, U32 length, compact JSON with keys
    /// `agentDriving`, `dragMode`, `hostFocusBorrowed`, `inputRefusal` (only
    /// when set) and `paused`, in sorted order.
    static func mirroirStatus(_ status: RFBMirroirStatus) throws -> RFBEncodedRect {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var payload: [UInt8] = []
        let json = try encoder.encode(status)
        payload.appendU32(UInt32(clamping: json.count))
        payload.append(contentsOf: json)
        return RFBEncodedRect(rect: .zero, encoding: RFBEncoding.mirroirStatus, payload: payload)
    }

    /// Open H.264: U32 data length, U32 flags, then `annexB`, zero or more
    /// whole Annex-B frames for the decoder context at `rect`. Empty data is a
    /// control message that only applies the flags.
    static func openH264(rect: RFBRect, flags: RFBH264Flags, annexB: [UInt8]) -> RFBEncodedRect {
        var payload: [UInt8] = []
        payload.reserveCapacity(8 + annexB.count)
        payload.appendU32(UInt32(clamping: annexB.count))
        payload.appendU32(flags.rawValue)
        payload.append(contentsOf: annexB)
        return RFBEncodedRect(rect: rect, encoding: RFBEncoding.openH264, payload: payload)
    }
}
