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
// ABOUTME: The PROXY protocol v2 header: written in front of a relayed stream, and parsed on a listener's side.
// ABOUTME: Binary, TCP over IPv4 or IPv6 only; a parser skips TLV bytes and refuses anything past 536 bytes.

import Foundation

/// PROXY protocol version 2, as the relay tunnel uses it.
enum ProxyProtocolV2 {

    /// The 12 bytes every v2 header starts with.
    static let signature: [UInt8] = [0x0d, 0x0a, 0x0d, 0x0a, 0x00, 0x0d, 0x0a, 0x51, 0x55, 0x49, 0x54, 0x0a]
    /// Version 2, command `PROXY`.
    static let proxyCommand: UInt8 = 0x21
    /// Version 2, command `LOCAL`: the sender speaks for itself.
    static let localCommand: UInt8 = 0x20
    /// TCP over IPv4.
    static let tcp4: UInt8 = 0x11
    /// TCP over IPv6.
    static let tcp6: UInt8 = 0x21
    /// Bytes before the address block: signature, command, family, length.
    static let fixedSize = 16
    /// Longest header a parser reads, TLV bytes included.
    static let maxSize = 536

    /// The header for the stream `open` starts: 28 bytes for IPv4, 52 for IPv6.
    static func header(for open: RelayTunnelFrame.Open) -> [UInt8] {
        let block = RelayTunnelCodec.addressBlock(of: open)
        return signature + [proxyCommand, open.family == .ipv4 ? tcp4 : tcp6]
            + RelayTunnelCodec.bigEndian(UInt16(block.count)) + block
    }

    /// The addresses a `PROXY` header states.
    struct Addresses: Equatable, Sendable {
        let family: RelayTunnelFrame.AddressFamily
        let sourceAddress: [UInt8]
        let destinationAddress: [UInt8]
        let sourcePort: UInt16
        let destinationPort: UInt16
    }

    /// A parsed header.
    struct Header: Equatable, Sendable {
        /// The stated addresses; nil for `LOCAL`, where the socket's own apply.
        let addresses: Addresses?
        /// Bytes the header took, TLV bytes included; the stream starts after them.
        let length: Int
    }

    /// Why bytes are not a v2 header a listener accepts.
    enum ParseError: Error, Equatable {
        case badSignature
        case unsupportedCommand(UInt8)
        case unsupportedFamily(UInt8)
        case tooLong(Int)
        case addressBlockTooShort(Int)
    }

    /// Parse the header at the start of `bytes`, or return nil when more
    /// bytes are needed to decide.
    ///
    /// - Throws: `ParseError` when the bytes cannot become a valid header.
    static func parse(_ bytes: [UInt8]) throws -> Header? {
        let seen = min(bytes.count, signature.count)
        guard Array(bytes[..<seen]) == Array(signature[..<seen]) else { throw ParseError.badSignature }
        guard bytes.count >= fixedSize else { return nil }
        let command = bytes[12]
        guard command == proxyCommand || command == localCommand else {
            throw ParseError.unsupportedCommand(command)
        }
        let blockLength = Int(bytes[14]) << 8 | Int(bytes[15])
        let total = fixedSize + blockLength
        guard total <= maxSize else { throw ParseError.tooLong(total) }
        guard bytes.count >= total else { return nil }
        if command == localCommand { return Header(addresses: nil, length: total) }
        let family: RelayTunnelFrame.AddressFamily
        switch bytes[13] {
        case tcp4: family = .ipv4
        case tcp6: family = .ipv6
        default: throw ParseError.unsupportedFamily(bytes[13])
        }
        let size = family.addressSize
        let needed = 2 * size + 4
        guard blockLength >= needed else { throw ParseError.addressBlockTooShort(blockLength) }
        let block = Array(bytes[fixedSize..<fixedSize + needed])
        let ports = block[(2 * size)...].map(UInt16.init)
        return Header(
            addresses: Addresses(
                family: family, sourceAddress: Array(block[..<size]), destinationAddress: Array(block[size..<2 * size]),
                sourcePort: ports[0] << 8 | ports[1], destinationPort: ports[2] << 8 | ports[3]),
            length: total)
    }
}
