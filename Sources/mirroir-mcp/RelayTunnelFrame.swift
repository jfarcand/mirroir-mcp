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
// ABOUTME: The frames, limits and error codes of the relay tunnel protocol, version 2, as value types.
// ABOUTME: RelayTunnelCodec turns them into bytes and back; nothing here touches a socket.

import Foundation

/// The constants of tunnel protocol version 2. None is negotiated.
enum RelayTunnelLimits {
    /// The version byte of every frame and of the signed bytes.
    static let version: UInt8 = 0x02
    /// The path of the WebSocket upgrade.
    static let path = "/tunnel/v2"
    /// The WebSocket subprotocol both sides must select.
    static let subprotocol = "mirroir-tunnel.v2"
    /// Bytes of the frame header.
    static let headerSize = 8
    /// Largest payload of one frame.
    static let maxPayload = 16_384
    /// Largest WebSocket message: a header and the largest payload.
    static let maxMessage = headerSize + maxPayload
    /// Bytes of the CHALLENGE nonce.
    static let nonceSize = 32
    /// Longest agent string of HELLO.
    static let maxAgent = 64
    /// Longest enrolment token of AUTH.
    static let maxToken = 255
    /// Longest hostname or SNI.
    static let maxHostname = 253
    /// Longest label of a hostname.
    static let maxLabel = 63
    /// Bytes of an uncompressed SEC 1 P-256 point.
    static let publicKeySize = 65
    /// First byte of an uncompressed SEC 1 point.
    static let uncompressedPointPrefix: UInt8 = 0x04
    /// Bytes of a P-256 coordinate, and of `r` and of `s`.
    static let coordinateSize = 32
    /// Bytes of a signature: `r` then `s`.
    static let signatureSize = 2 * coordinateSize
    /// Bytes of a PING or PONG payload.
    static let pingSize = 8
    /// Largest WINDOW increment.
    static let maxWindowIncrement: UInt32 = 2_147_483_647
    /// Legal `max_streams` of READY.
    static let maxStreamsRange: ClosedRange<UInt16> = 1...1024
    /// Legal `initial_window` of READY.
    static let initialWindowRange: ClosedRange<UInt32> = 16_384...16_777_216
    /// Bytes the relay may send ahead of this Mac's reads, across all the streams of a
    /// tunnel: the streams open at once are capped so that their count times
    /// `initial_window` stays within it, whatever READY allows. Four times what the
    /// default limits pin (64 streams of 262144 bytes).
    static let maxReceiveBuffer = 67_108_864
    /// Legal `ping_interval_secs` of READY.
    static let pingIntervalRange: ClosedRange<UInt16> = 5...300
    /// Largest `idle_timeout_secs` of READY.
    static let maxIdleTimeout: UInt16 = 900
    /// Shortest device hostname of READY: two one-byte labels and a dot.
    static let minDeviceHostname = 3
    /// Seconds TCP, TLS and the WebSocket upgrade may take together.
    static let dialTimeout: TimeInterval = 10
    /// Seconds from the WebSocket upgrade to READY.
    static let handshakeTimeout: TimeInterval = 10
    /// Seconds the local target has to accept a connection.
    static let localConnectTimeout: TimeInterval = 5
    /// Seconds a tunnel lives after a GOAWAY(NO_ERROR) while streams remain.
    static let drainTimeout: TimeInterval = 30
}

/// The error codes of RESET and GOAWAY.
enum RelayErrorCode: UInt16, CaseIterable, Sendable {
    case noError = 0x0000
    case protocolError = 0x0001
    case unsupportedVersion = 0x0002
    case frameTooLarge = 0x0003
    case flowControlError = 0x0004
    case handshakeTimeout = 0x0005
    case idleTimeout = 0x0006
    case authFailed = 0x0007
    case deviceRevoked = 0x0008
    case enrolmentRejected = 0x0009
    case replaced = 0x000a
    case connectFailed = 0x000b
    case cancelled = 0x000c
    case refusedStream = 0x000d
    case internalError = 0x000e
    case rateLimited = 0x000f

    /// The code a receiver acts on: one it does not know is `internalError`.
    init(wire: UInt16) {
        self = RelayErrorCode(rawValue: wire) ?? .internalError
    }

    /// The name the protocol gives the code, as logs print it.
    var name: String {
        switch self {
        case .noError: return "NO_ERROR"
        case .protocolError: return "PROTOCOL_ERROR"
        case .unsupportedVersion: return "UNSUPPORTED_VERSION"
        case .frameTooLarge: return "FRAME_TOO_LARGE"
        case .flowControlError: return "FLOW_CONTROL_ERROR"
        case .handshakeTimeout: return "HANDSHAKE_TIMEOUT"
        case .idleTimeout: return "IDLE_TIMEOUT"
        case .authFailed: return "AUTH_FAILED"
        case .deviceRevoked: return "DEVICE_REVOKED"
        case .enrolmentRejected: return "ENROLMENT_REJECTED"
        case .replaced: return "REPLACED"
        case .connectFailed: return "CONNECT_FAILED"
        case .cancelled: return "CANCELLED"
        case .refusedStream: return "REFUSED_STREAM"
        case .internalError: return "INTERNAL_ERROR"
        case .rateLimited: return "RATE_LIMITED"
        }
    }
}

/// The frame type codes.
enum RelayFrameType: UInt8, CaseIterable, Sendable {
    case hello = 0x01
    case challenge = 0x02
    case auth = 0x03
    case ready = 0x04
    case open = 0x05
    case data = 0x06
    case window = 0x07
    case close = 0x08
    case reset = 0x09
    case ping = 0x0a
    case pong = 0x0b
    case goaway = 0x0c
    /// The connector's word that a request on the stream proved an OAuth access token.
    case authenticated = 0x0d

    /// Whether frames of this type travel on a stream; the others use stream 0.
    var isStreamFrame: Bool {
        switch self {
        case .open, .data, .window, .close, .reset, .authenticated: return true
        case .hello, .challenge, .auth, .ready, .ping, .pong, .goaway: return false
        }
    }
}

/// One frame of the tunnel. Byte fields are plain arrays so that indexing
/// starts at zero; error codes stay raw so an unknown one encodes back unchanged.
enum RelayTunnelFrame: Equatable, Sendable {
    case hello(Hello)
    case challenge(Challenge)
    case auth(Auth)
    case ready(Ready)
    case open(streamID: UInt32, Open)
    case data(streamID: UInt32, [UInt8])
    case window(streamID: UInt32, increment: UInt32)
    case close(streamID: UInt32)
    case reset(streamID: UInt32, code: UInt16)
    case ping([UInt8])
    case pong([UInt8])
    case goaway(code: UInt16, lastStreamID: UInt32)
    /// Connector to relay only, at most once per stream: serve admitted a
    /// request on the stream with a valid access token. No payload.
    case authenticated(streamID: UInt32)

    /// Whether the device is already enrolled.
    enum Mode: UInt8, Sendable {
        case attach = 0x01
        case enrol = 0x02
    }

    /// The connector's first frame.
    struct Hello: Equatable, Sendable {
        let mode: Mode
        /// The device public key, an uncompressed SEC 1 point (65 bytes).
        let publicKey: [UInt8]
        /// Software name and version, printable ASCII, at most 64 bytes.
        let agent: String
    }

    /// The relay's nonce and the name it answers to.
    struct Challenge: Equatable, Sendable {
        let nonce: [UInt8]
        let relayHostname: String
    }

    /// The device's proof, and the enrolment token when it enrols.
    struct Auth: Equatable, Sendable {
        /// `r` then `s`, 32 bytes each.
        let signature: [UInt8]
        /// Empty for ATTACH.
        let enrolmentToken: [UInt8]
    }

    /// The end of a successful handshake: the device's name and the tunnel's limits.
    struct Ready: Equatable, Sendable {
        let deviceHostname: String
        let maxStreams: UInt16
        let initialWindow: UInt32
        let pingIntervalSecs: UInt16
        let idleTimeoutSecs: UInt16
    }

    /// The address family of an OPEN, with the size of its addresses.
    enum AddressFamily: UInt8, Sendable {
        case ipv4 = 0x04
        case ipv6 = 0x06

        /// Bytes of one address.
        var addressSize: Int { self == .ipv4 ? 4 : 16 }
    }

    /// A new stream: who connected to the relay, where, and for which name.
    struct Open: Equatable, Sendable {
        let family: AddressFamily
        let sourceAddress: [UInt8]
        let destinationAddress: [UInt8]
        let sourcePort: UInt16
        let destinationPort: UInt16
        let sni: String
    }

    /// The frame's type code.
    var type: RelayFrameType {
        switch self {
        case .hello: return .hello
        case .challenge: return .challenge
        case .auth: return .auth
        case .ready: return .ready
        case .open: return .open
        case .data: return .data
        case .window: return .window
        case .close: return .close
        case .reset: return .reset
        case .ping: return .ping
        case .pong: return .pong
        case .goaway: return .goaway
        case .authenticated: return .authenticated
        }
    }

    /// The stream the frame travels on; 0 for tunnel frames.
    var streamID: UInt32 {
        switch self {
        case .open(let id, _), .data(let id, _), .window(let id, _), .close(let id), .reset(let id, _),
             .authenticated(let id):
            return id
        case .hello, .challenge, .auth, .ready, .ping, .pong, .goaway:
            return 0
        }
    }
}

/// Hostnames as the protocol writes them: 1 to 253 bytes of labels joined by
/// single dots, each label 1 to 63 bytes of `a-z`, `0-9` and `-`, not
/// starting or ending with `-`. No trailing dot and no uppercase letter.
enum RelayHostname {

    private static let dot = UInt8(ascii: ".")
    private static let hyphen = UInt8(ascii: "-")

    /// The labels of `bytes` when it is a hostname, or nil.
    static func labels(_ bytes: [UInt8]) -> [[UInt8]]? {
        guard (1...RelayTunnelLimits.maxHostname).contains(bytes.count) else { return nil }
        let labels = bytes.split(separator: dot, omittingEmptySubsequences: false).map(Array.init)
        for label in labels {
            guard (1...RelayTunnelLimits.maxLabel).contains(label.count),
                  label.first != hyphen, label.last != hyphen,
                  label.allSatisfy(isLabelByte) else { return nil }
        }
        return labels
    }

    /// Whether `bytes` is a hostname with at least `minimumLabels` labels.
    static func isValid(_ bytes: [UInt8], minimumLabels: Int = 1) -> Bool {
        guard let labels = labels(bytes) else { return false }
        return labels.count >= minimumLabels
    }

    /// Whether `name` is a hostname as the protocol writes it.
    static func isValid(_ name: String) -> Bool {
        isValid(Array(name.utf8))
    }

    private static func isLabelByte(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
            || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == hyphen
    }
}
