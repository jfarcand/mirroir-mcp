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
// ABOUTME: Server-side RFC 6455 WebSocket framing: the accept key, an incremental parser of client frames, server frames.
// ABOUTME: Client frames must be masked; binary messages carry RFB bytes, text is refused, ping and close are answered.

import CryptoKit
import Foundation

/// Why a WebSocket byte stream was refused; the connection then closes with `closeCode`.
enum WebSocketError: Error, Equatable, Sendable {
    /// A client frame without the mask bit (RFC 6455 5.1: the server must close).
    case unmaskedClientFrame
    /// Reserved bits set with no extension negotiated.
    case reservedBitsSet
    /// An opcode RFC 6455 reserves.
    case unknownOpcode(UInt8)
    /// A control frame that is fragmented or longer than 125 bytes.
    case malformedControlFrame
    /// A continuation with no message to continue, or a new message inside one.
    case badFragmentation
    /// A message longer than the parser accepts.
    case messageTooLarge(Int)
    /// A text message: the viewer's RFB stream is binary only.
    case textMessage

    /// The close status this error is answered with.
    var closeCode: UInt16 {
        switch self {
        case .messageTooLarge: return WebSocketFraming.CloseCode.messageTooBig
        case .textMessage: return WebSocketFraming.CloseCode.unsupportedData
        default: return WebSocketFraming.CloseCode.protocolError
        }
    }
}

/// One complete message from the client.
enum WebSocketMessage: Equatable, Sendable {
    /// A binary message: RFB bytes.
    case binary([UInt8])
    /// A ping; answer with a pong carrying the same payload.
    case ping([UInt8])
    /// A pong; nothing to do.
    case pong
    /// The client is closing, with its status code when it gave one.
    case close(code: UInt16?)
}

/// RFC 6455 constants and the server's frame builder.
enum WebSocketFraming {

    /// The GUID RFC 6455 section 1.3 appends to the client's key.
    static let acceptGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    /// The only protocol version RFC 6455 defines.
    static let version = "13"

    /// Frame opcodes (RFC 6455 5.2).
    enum Opcode {
        static let continuation: UInt8 = 0x0
        static let text: UInt8 = 0x1
        static let binary: UInt8 = 0x2
        static let close: UInt8 = 0x8
        static let ping: UInt8 = 0x9
        static let pong: UInt8 = 0xA
    }

    /// Close status codes (RFC 6455 7.4.1).
    enum CloseCode {
        static let normal: UInt16 = 1000
        static let goingAway: UInt16 = 1001
        static let protocolError: UInt16 = 1002
        static let unsupportedData: UInt16 = 1003
        static let policyViolation: UInt16 = 1008
        static let messageTooBig: UInt16 = 1009
    }

    /// Longest payload of a control frame.
    static let maxControlPayload = 125

    /// `Sec-WebSocket-Accept` for a client's `Sec-WebSocket-Key`:
    /// base64(SHA-1(key + GUID)).
    static func acceptKey(for key: String) -> String {
        Data(Insecure.SHA1.hash(data: Data((key + acceptGUID).utf8))).base64EncodedString()
    }

    /// Whether `key` is a valid `Sec-WebSocket-Key`: base64 of 16 bytes.
    static func isValidKey(_ key: String) -> Bool {
        Data(base64Encoded: key)?.count == 16
    }

    /// One unmasked server frame, FIN set.
    static func frame(opcode: UInt8, payload: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [0x80 | opcode]
        let count = payload.count
        if count < 126 {
            out.append(UInt8(count))
        } else if count <= Int(UInt16.max) {
            out.append(126)
            out.appendU16(UInt16(count))
        } else {
            out.append(127)
            out.appendU32(UInt32(truncatingIfNeeded: UInt64(count) >> 32))
            out.appendU32(UInt32(truncatingIfNeeded: count))
        }
        out.append(contentsOf: payload)
        return out
    }

    /// A binary message carrying `payload`.
    static func binary(_ payload: [UInt8]) -> [UInt8] {
        frame(opcode: Opcode.binary, payload: payload)
    }

    /// A close frame with `code`.
    static func close(code: UInt16) -> [UInt8] {
        var payload: [UInt8] = []
        payload.appendU16(code)
        return frame(opcode: Opcode.close, payload: payload)
    }
}

/// The pongs owed to a client: one on its way at a time, and the latest ping waiting (RFC 6455, 5.5.3). A client
/// that pings and reads nothing gets no more kept for it than that.
struct WebSocketPongs {
    private var isSending = false
    private var waiting: [UInt8]?

    /// The client pinged: what to answer now, if anything.
    mutating func pinged(_ payload: [UInt8]) -> [UInt8]? {
        guard isSending else {
            isSending = true
            return payload
        }
        waiting = payload
        return nil
    }

    /// The pong on its way left: the next one to send.
    mutating func left() -> [UInt8]? {
        defer { waiting = nil }
        isSending = waiting != nil
        return waiting
    }
}

/// Turns the client's bytes into messages. Bytes arrive in any chunks; a
/// frame split anywhere parses the same as one read whole. Fragmented binary
/// messages are reassembled; control frames may arrive between fragments.
struct WebSocketFrameParser {
    /// Longest message accepted, in bytes.
    let maxMessageBytes: Int

    private var buffer: [UInt8] = []
    private var fragments: [UInt8]?
    private var fragmentCount = 0

    static let defaultMaxMessageBytes = 4 * 1024 * 1024
    /// Most frames one message may come in.
    static let maxFragments = 1_024

    /// A parser accepting messages up to `maxMessageBytes`.
    init(maxMessageBytes: Int = Self.defaultMaxMessageBytes) {
        self.maxMessageBytes = maxMessageBytes
    }

    /// Add received bytes.
    mutating func append<Bytes: Sequence>(_ bytes: Bytes) where Bytes.Element == UInt8 {
        buffer.append(contentsOf: bytes)
    }

    /// The next complete message, nil when more bytes are needed, or a throw
    /// for a stream the server must close.
    mutating func next() throws -> WebSocketMessage? {
        while let frame = try nextFrame() {
            if let message = try handle(frame) { return message }
        }
        return nil
    }

    private struct Frame {
        let fin: Bool
        let opcode: UInt8
        let payload: [UInt8]
    }

    private mutating func handle(_ frame: Frame) throws -> WebSocketMessage? {
        switch frame.opcode {
        case WebSocketFraming.Opcode.ping:
            return .ping(frame.payload)
        case WebSocketFraming.Opcode.pong:
            return .pong
        case WebSocketFraming.Opcode.close:
            let code = frame.payload.count >= 2 ? UInt16(frame.payload[0]) << 8 | UInt16(frame.payload[1]) : nil
            return .close(code: code)
        case WebSocketFraming.Opcode.text:
            throw WebSocketError.textMessage
        case WebSocketFraming.Opcode.binary:
            guard fragments == nil else { throw WebSocketError.badFragmentation }
            if frame.fin { return .binary(frame.payload) }
            fragments = frame.payload
            fragmentCount = 1
            return nil
        case WebSocketFraming.Opcode.continuation:
            fragmentCount += 1
            // An empty one that is not the last adds nothing but work.
            guard var partial = fragments, frame.fin || !frame.payload.isEmpty, fragmentCount <= Self.maxFragments else {
                throw WebSocketError.badFragmentation
            }
            // Taken out while it grows, or every frame would copy the whole message.
            fragments = nil
            partial.append(contentsOf: frame.payload)
            guard partial.count <= maxMessageBytes else { throw WebSocketError.messageTooLarge(partial.count) }
            if frame.fin { return .binary(partial) }
            fragments = partial
            return nil
        default:
            throw WebSocketError.unknownOpcode(frame.opcode)
        }
    }

    /// The next whole frame, unmasked, or nil when it is not all in yet.
    private mutating func nextFrame() throws -> Frame? {
        guard buffer.count >= 2 else { return nil }
        let first = buffer[0]
        let second = buffer[1]
        guard first & 0x70 == 0 else { throw WebSocketError.reservedBitsSet }
        guard second & 0x80 != 0 else { throw WebSocketError.unmaskedClientFrame }
        let fin = first & 0x80 != 0
        let opcode = first & 0x0F
        let isControl = opcode & 0x08 != 0
        var offset = 2
        var length = Int(second & 0x7F)
        if length == 126 {
            guard buffer.count >= offset + 2 else { return nil }
            length = Int(buffer[offset]) << 8 | Int(buffer[offset + 1])
            offset += 2
        } else if length == 127 {
            guard buffer.count >= offset + 8 else { return nil }
            var wide: UInt64 = 0
            for index in offset..<(offset + 8) { wide = wide << 8 | UInt64(buffer[index]) }
            guard wide <= UInt64(maxMessageBytes) else { throw WebSocketError.messageTooLarge(Int(clamping: wide)) }
            length = Int(wide)
            offset += 8
        }
        if isControl, !fin || length > WebSocketFraming.maxControlPayload {
            throw WebSocketError.malformedControlFrame
        }
        guard length <= maxMessageBytes else { throw WebSocketError.messageTooLarge(length) }
        guard buffer.count >= offset + 4 + length else { return nil }
        let mask = Array(buffer[offset..<(offset + 4)])
        offset += 4
        var payload = Array(buffer[offset..<(offset + length)])
        for index in payload.indices { payload[index] ^= mask[index & 3] }
        buffer.removeFirst(offset + length)
        return Frame(fin: fin, opcode: opcode, payload: payload)
    }
}
