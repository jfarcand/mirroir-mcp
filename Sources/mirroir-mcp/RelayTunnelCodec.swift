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
// ABOUTME: Encodes and decodes the frames of the relay tunnel protocol, one whole WebSocket message at a time.
// ABOUTME: Decoding applies the protocol's seven rules in order and reports the first that fails with its error code.

import Foundation

/// Why a message is not a frame: the error code to put in GOAWAY and the
/// number of the decoding rule that failed first.
struct RelayDecodeFailure: Error, Equatable, Sendable {
    let code: RelayErrorCode
    let rule: Int
}

/// A frame whose fields break the protocol's rules, so it has no encoding.
struct RelayEncodeFailure: Error, Equatable, Sendable {
    let type: RelayFrameType
}

/// The byte codec of the tunnel. Pure: bytes in, a frame or a failure out.
enum RelayTunnelCodec {

    /// The bytes of `frame`: an 8-byte header and its payload.
    ///
    /// - Throws: `RelayEncodeFailure` for a frame the decoding rules reject.
    static func encode(_ frame: RelayTunnelFrame) throws -> [UInt8] {
        let payload = payload(of: frame)
        guard payload.count <= RelayTunnelLimits.maxPayload else { throw RelayEncodeFailure(type: frame.type) }
        var bytes: [UInt8] = [RelayTunnelLimits.version, frame.type.rawValue]
        bytes += bigEndian(UInt16(truncatingIfNeeded: payload.count))
        bytes += bigEndian(frame.streamID)
        bytes += payload
        // A field out of range, or a length that does not fit its prefix, shows as a frame that does not decode back.
        guard let decoded = try? decode(bytes), decoded == frame else { throw RelayEncodeFailure(type: frame.type) }
        return bytes
    }

    /// The frame in `message`, one whole WebSocket binary message.
    ///
    /// - Throws: `RelayDecodeFailure` naming the first rule that fails.
    static func decode(_ message: [UInt8]) throws -> RelayTunnelFrame {
        guard message.count >= RelayTunnelLimits.headerSize else { throw failure(.protocolError, rule: 1) }
        guard message[0] == RelayTunnelLimits.version else { throw failure(.unsupportedVersion, rule: 2) }
        let length = Int(message[2]) << 8 | Int(message[3])
        guard length <= RelayTunnelLimits.maxPayload, message.count <= RelayTunnelLimits.maxMessage else {
            throw failure(.frameTooLarge, rule: 3)
        }
        guard message.count == RelayTunnelLimits.headerSize + length else { throw failure(.protocolError, rule: 4) }
        guard let type = RelayFrameType(rawValue: message[1]) else { throw failure(.protocolError, rule: 5) }
        let streamID = message[4...7].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard type.isStreamFrame == (streamID != 0) else { throw failure(.protocolError, rule: 6) }
        var reader = Reader(bytes: Array(message[RelayTunnelLimits.headerSize...]))
        guard let frame = frame(type, streamID: streamID, from: &reader), reader.isAtEnd else {
            throw failure(.protocolError, rule: 7)
        }
        return frame
    }

    private static func failure(_ code: RelayErrorCode, rule: Int) -> RelayDecodeFailure {
        RelayDecodeFailure(code: code, rule: rule)
    }

    // MARK: - Payload layouts

    private static func payload(of frame: RelayTunnelFrame) -> [UInt8] {
        switch frame {
        case .hello(let hello):
            let agent = Array(hello.agent.utf8)
            return [hello.mode.rawValue] + hello.publicKey + [UInt8(truncatingIfNeeded: agent.count)] + agent
        case .challenge(let challenge):
            let hostname = Array(challenge.relayHostname.utf8)
            return challenge.nonce + [UInt8(truncatingIfNeeded: hostname.count)] + hostname
        case .auth(let auth):
            return auth.signature + [UInt8(truncatingIfNeeded: auth.enrolmentToken.count)] + auth.enrolmentToken
        case .ready(let ready):
            let hostname = Array(ready.deviceHostname.utf8)
            return [UInt8(truncatingIfNeeded: hostname.count)] + hostname + bigEndian(ready.maxStreams)
                + bigEndian(ready.initialWindow) + bigEndian(ready.pingIntervalSecs)
                + bigEndian(ready.idleTimeoutSecs)
        case .open(_, let open):
            let sni = Array(open.sni.utf8)
            return [open.family.rawValue] + addressBlock(of: open) + [UInt8(truncatingIfNeeded: sni.count)] + sni
        case .data(_, let bytes):
            return bytes
        case .window(_, let increment):
            return bigEndian(increment)
        case .close, .authenticated:
            return []
        case .reset(_, let code):
            return bigEndian(code)
        case .ping(let opaque), .pong(let opaque):
            return opaque
        case .goaway(let code, let lastStreamID):
            return bigEndian(code) + bigEndian(lastStreamID)
        }
    }

    /// The addresses and ports of `open`, in the order and encoding of the
    /// PROXY protocol v2 address block.
    static func addressBlock(of open: RelayTunnelFrame.Open) -> [UInt8] {
        open.sourceAddress + open.destinationAddress + bigEndian(open.sourcePort) + bigEndian(open.destinationPort)
    }

    private static func frame(_ type: RelayFrameType, streamID: UInt32, from reader: inout Reader) -> RelayTunnelFrame? {
        switch type {
        case .hello: return hello(&reader)
        case .challenge: return challenge(&reader)
        case .auth: return auth(&reader)
        case .ready: return ready(&reader)
        case .open: return open(streamID, &reader)
        case .data:
            let bytes = reader.rest()
            return bytes.isEmpty ? nil : .data(streamID: streamID, bytes)
        case .window:
            guard let increment = reader.u32(), (1...RelayTunnelLimits.maxWindowIncrement).contains(increment) else {
                return nil
            }
            return .window(streamID: streamID, increment: increment)
        case .close:
            return .close(streamID: streamID)
        case .authenticated:
            return .authenticated(streamID: streamID)
        case .reset:
            return reader.u16().map { .reset(streamID: streamID, code: $0) }
        case .ping:
            return reader.bytes(RelayTunnelLimits.pingSize).map { .ping($0) }
        case .pong:
            return reader.bytes(RelayTunnelLimits.pingSize).map { .pong($0) }
        case .goaway:
            guard let code = reader.u16(), let last = reader.u32() else { return nil }
            return .goaway(code: code, lastStreamID: last)
        }
    }

    private static func hello(_ reader: inout Reader) -> RelayTunnelFrame? {
        guard let modeByte = reader.u8(), let mode = RelayTunnelFrame.Mode(rawValue: modeByte),
              let key = reader.bytes(RelayTunnelLimits.publicKeySize),
              key.first == RelayTunnelLimits.uncompressedPointPrefix,
              let agent = reader.prefixed(), agent.count <= RelayTunnelLimits.maxAgent,
              agent.allSatisfy({ (0x20...0x7e).contains($0) }) else { return nil }
        return .hello(.init(mode: mode, publicKey: key, agent: String(decoding: agent, as: UTF8.self)))
    }

    private static func challenge(_ reader: inout Reader) -> RelayTunnelFrame? {
        guard let nonce = reader.bytes(RelayTunnelLimits.nonceSize),
              let hostname = reader.prefixed(), RelayHostname.isValid(hostname) else { return nil }
        return .challenge(.init(nonce: nonce, relayHostname: String(decoding: hostname, as: UTF8.self)))
    }

    private static func auth(_ reader: inout Reader) -> RelayTunnelFrame? {
        guard let signature = reader.bytes(RelayTunnelLimits.signatureSize),
              let token = reader.prefixed() else { return nil }
        return .auth(.init(signature: signature, enrolmentToken: token))
    }

    private static func ready(_ reader: inout Reader) -> RelayTunnelFrame? {
        guard let hostname = reader.prefixed(), hostname.count >= RelayTunnelLimits.minDeviceHostname,
              RelayHostname.isValid(hostname, minimumLabels: 2),
              let maxStreams = reader.u16(), RelayTunnelLimits.maxStreamsRange.contains(maxStreams),
              let window = reader.u32(), RelayTunnelLimits.initialWindowRange.contains(window),
              let ping = reader.u16(), RelayTunnelLimits.pingIntervalRange.contains(ping),
              let idle = reader.u16(), idle > ping, idle <= RelayTunnelLimits.maxIdleTimeout else { return nil }
        return .ready(.init(deviceHostname: String(decoding: hostname, as: UTF8.self), maxStreams: maxStreams,
                            initialWindow: window, pingIntervalSecs: ping, idleTimeoutSecs: idle))
    }

    private static func open(_ streamID: UInt32, _ reader: inout Reader) -> RelayTunnelFrame? {
        guard let familyByte = reader.u8(), let family = RelayTunnelFrame.AddressFamily(rawValue: familyByte),
              let source = reader.bytes(family.addressSize), let destination = reader.bytes(family.addressSize),
              let sourcePort = reader.u16(), let destinationPort = reader.u16(),
              let sni = reader.prefixed(), RelayHostname.isValid(sni) else { return nil }
        return .open(streamID: streamID, .init(
            family: family, sourceAddress: source, destinationAddress: destination, sourcePort: sourcePort,
            destinationPort: destinationPort, sni: String(decoding: sni, as: UTF8.self)))
    }

    // MARK: - Bytes

    /// `value` as big-endian bytes.
    static func bigEndian<Value: FixedWidthInteger>(_ value: Value) -> [UInt8] {
        withUnsafeBytes(of: value.bigEndian) { Array($0) }
    }

    /// Reads fields off the front of a payload; every read is nil past the end.
    private struct Reader {
        let bytes: [UInt8]
        var offset = 0

        var isAtEnd: Bool { offset == bytes.count }

        mutating func bytes(_ count: Int) -> [UInt8]? {
            guard bytes.count - offset >= count else { return nil }
            defer { offset += count }
            return Array(bytes[offset..<offset + count])
        }

        mutating func rest() -> [UInt8] {
            defer { offset = bytes.count }
            return Array(bytes[offset...])
        }

        mutating func u8() -> UInt8? { bytes(1)?.first }

        mutating func u16() -> UInt16? {
            bytes(2).map { $0.reduce(UInt16(0)) { $0 << 8 | UInt16($1) } }
        }

        mutating func u32() -> UInt32? {
            bytes(4).map { $0.reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
        }

        /// A field behind a one-byte length.
        mutating func prefixed() -> [UInt8]? {
            guard let length = u8() else { return nil }
            return bytes(Int(length))
        }
    }
}
