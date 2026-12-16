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
// ABOUTME: Reads the ALPN protocols and server name a TLS ClientHello offers, from the first bytes of a connection.
// ABOUTME: Bounded and defensive: a ClientHello split over records is reassembled up to a cap; anything malformed is "not one".

import Foundation

/// Parses the start of a TLS connection (RFC 8446 section 4.1.2, RFC 5246 section 6.2).
enum TLSClientHelloParser {

    /// What the bytes seen so far are.
    enum Result: Equatable {
        /// A ClientHello may still be complete with more bytes.
        case needMore
        /// A whole ClientHello, with what it offers.
        case clientHello(ClientHello)
        /// Not a ClientHello: another protocol, a malformed one, or one larger than the cap.
        case notClientHello
    }

    /// What a ClientHello offers.
    struct ClientHello: Equatable {
        /// The ALPN protocol names (RFC 7301), in the client's order; empty without the extension.
        let applicationProtocols: [String]
        /// The host_name of the server_name extension (RFC 6066), or nil.
        let serverName: String?
    }

    /// Most bytes looked at: one full record plus its header, enough for every ClientHello seen in practice.
    static let maxBytes = 16_384 + recordHeaderLength * 2
    static let recordHeaderLength = 5
    private static let handshakeContentType: UInt8 = 0x16
    private static let clientHelloType: UInt8 = 0x01
    private static let handshakeHeaderLength = 4
    private static let randomLength = 32
    private static let serverNameExtension: UInt16 = 0x0000
    private static let alpnExtension: UInt16 = 0x0010
    private static let hostNameType: UInt8 = 0

    /// Look at the first bytes a client sent.
    static func parse(_ bytes: [UInt8]) -> Result {
        let window = bytes.prefix(maxBytes)
        // Handshake bytes reassembled from consecutive handshake records.
        var handshake: [UInt8] = []
        var offset = window.startIndex
        while true {
            guard window.endIndex - offset >= recordHeaderLength else {
                return window.count >= maxBytes ? .notClientHello : .needMore
            }
            guard window[offset] == handshakeContentType, window[offset + 1] == 0x03 else { return .notClientHello }
            let recordLength = Int(window[offset + 3]) << 8 | Int(window[offset + 4])
            guard recordLength > 0 else { return .notClientHello }
            let start = offset + recordHeaderLength
            let available = min(recordLength, window.endIndex - start)
            handshake += window[start..<(start + available)]
            if let result = clientHello(in: handshake) { return result }
            guard available == recordLength else {
                return window.count >= maxBytes ? .notClientHello : .needMore
            }
            offset = start + recordLength
        }
    }

    /// The result when `handshake` holds a whole ClientHello or proves there is none; nil to read on.
    private static func clientHello(in handshake: [UInt8]) -> Result? {
        guard let type = handshake.first else { return nil }
        guard type == clientHelloType else { return .notClientHello }
        guard handshake.count >= handshakeHeaderLength else { return nil }
        let length = Int(handshake[1]) << 16 | Int(handshake[2]) << 8 | Int(handshake[3])
        guard length + handshakeHeaderLength <= maxBytes else { return .notClientHello }
        guard handshake.count >= handshakeHeaderLength + length else { return nil }
        var reader = Reader(Array(handshake[handshakeHeaderLength..<(handshakeHeaderLength + length)]))
        guard let hello = reader.readClientHello() else { return .notClientHello }
        return .clientHello(hello)
    }

    /// A cursor over a ClientHello's body that fails, rather than traps, on every short read.
    private struct Reader {
        private let bytes: [UInt8]
        private var position = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        var atEnd: Bool { position == bytes.count }

        mutating func take(_ count: Int) -> ArraySlice<UInt8>? {
            guard count >= 0, bytes.count - position >= count else { return nil }
            defer { position += count }
            return bytes[position..<(position + count)]
        }

        mutating func uint8() -> Int? { take(1).map { Int($0[$0.startIndex]) } }

        mutating func uint16() -> Int? {
            take(2).map { Int($0[$0.startIndex]) << 8 | Int($0[$0.startIndex + 1]) }
        }

        /// A vector with a `width`-byte length prefix.
        mutating func vector(width: Int) -> ArraySlice<UInt8>? {
            guard let count = width == 1 ? uint8() : uint16() else { return nil }
            return take(count)
        }

        mutating func readClientHello() -> ClientHello? {
            guard take(2) != nil, take(randomLength) != nil,
                  vector(width: 1) != nil,   // legacy_session_id
                  vector(width: 2) != nil,   // cipher_suites
                  vector(width: 1) != nil    // legacy_compression_methods
            else { return nil }
            // A ClientHello without extensions is legal before TLS 1.3.
            if atEnd { return ClientHello(applicationProtocols: [], serverName: nil) }
            guard let extensions = vector(width: 2), atEnd else { return nil }
            var list = Reader(Array(extensions))
            var protocols: [String] = []
            var serverName: String?
            while !list.atEnd {
                guard let type = list.uint16(), let data = list.vector(width: 2) else { return nil }
                switch UInt16(type) {
                case alpnExtension:
                    guard let names = Self.protocolNames(Array(data)) else { return nil }
                    protocols = names
                case serverNameExtension:
                    guard let name = Self.hostName(Array(data)) else { return nil }
                    serverName = name
                default:
                    break
                }
            }
            return ClientHello(applicationProtocols: protocols, serverName: serverName)
        }

        /// The ProtocolNameList of an ALPN extension; nil when malformed or empty.
        static func protocolNames(_ data: [UInt8]) -> [String]? {
            var reader = Reader(data)
            guard let list = reader.vector(width: 2), reader.atEnd, !list.isEmpty else { return nil }
            var names = Reader(Array(list))
            var result: [String] = []
            while !names.atEnd {
                guard let name = names.vector(width: 1), !name.isEmpty else { return nil }
                result.append(String(decoding: name, as: UTF8.self))
            }
            return result
        }

        /// The host_name of a server_name extension; nil when malformed.
        static func hostName(_ data: [UInt8]) -> String? {
            var reader = Reader(data)
            guard let list = reader.vector(width: 2), reader.atEnd else { return nil }
            var names = Reader(Array(list))
            while !names.atEnd {
                guard let type = names.uint8(), let name = names.vector(width: 2) else { return nil }
                if UInt8(type) == hostNameType { return String(decoding: name, as: UTF8.self) }
            }
            return nil
        }
    }
}
