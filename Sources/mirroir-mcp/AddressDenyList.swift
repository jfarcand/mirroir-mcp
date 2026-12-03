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
// ABOUTME: Tells globally routable IP addresses from the rest: private, loopback, link-local, shared, documentation, multicast.
// ABOUTME: An IPv4-mapped, IPv4-compatible or NAT64 (64:ff9b::/96) IPv6 address is judged by the IPv4 address inside it.

import Foundation
import Network

/// The address blocks that are not globally reachable (the IANA IPv4 and
/// IPv6 special-purpose registries, reduced to the blocks a public server
/// must not be on or be sent to).
enum AddressDenyList {

    /// An address prefix: its leading bytes and how many bits of them count.
    struct Block {
        let prefix: [UInt8]
        let bits: Int

        func contains(_ address: [UInt8]) -> Bool {
            guard address.count * 8 >= bits, prefix.count * 8 >= bits else { return false }
            let whole = bits / 8
            guard Array(address.prefix(whole)) == Array(prefix.prefix(whole)) else { return false }
            let rest = bits % 8
            guard rest > 0 else { return true }
            let mask = UInt8(0xFF) << (8 - rest)
            return address[whole] & mask == prefix[whole] & mask
        }
    }

    static let ipv4: [Block] = [
        Block(prefix: [0], bits: 8),                  // "this network"
        Block(prefix: [10], bits: 8),                 // private
        Block(prefix: [100, 64], bits: 10),           // carrier-grade NAT
        Block(prefix: [127], bits: 8),                // loopback
        Block(prefix: [169, 254], bits: 16),          // link-local, cloud metadata
        Block(prefix: [172, 16], bits: 12),           // private
        Block(prefix: [192, 0, 0], bits: 24),         // protocol assignments
        Block(prefix: [192, 0, 2], bits: 24),         // documentation
        Block(prefix: [192, 88, 99], bits: 24),       // 6to4 relay
        Block(prefix: [192, 168], bits: 16),          // private
        Block(prefix: [198, 18], bits: 15),           // benchmarking
        Block(prefix: [198, 51, 100], bits: 24),      // documentation
        Block(prefix: [203, 0, 113], bits: 24),       // documentation
        Block(prefix: [224], bits: 4),                // multicast
        Block(prefix: [240], bits: 4),                // reserved, broadcast
    ]

    static let ipv6: [Block] = [
        Block(prefix: [UInt8](repeating: 0, count: 16), bits: 128),                 // unspecified
        Block(prefix: [UInt8](repeating: 0, count: 15) + [1], bits: 128),           // loopback
        Block(prefix: [0x00, 0x64, 0xFF, 0x9B, 0x00, 0x01], bits: 48),              // local NAT64
        Block(prefix: [0x01, 0x00] + [UInt8](repeating: 0, count: 6), bits: 64),    // discard
        Block(prefix: [0x20, 0x01, 0x00], bits: 23),                                // protocol assignments
        Block(prefix: [0x20, 0x01, 0x0D, 0xB8], bits: 32),                          // documentation
        Block(prefix: [0x20, 0x02], bits: 16),                                      // 6to4
        Block(prefix: [0x3F, 0xFF, 0x00], bits: 20),                                // documentation
        Block(prefix: [0xFC], bits: 7),                                             // unique local
        Block(prefix: [0xFE, 0x80], bits: 10),                                      // link-local
        Block(prefix: [0xFF], bits: 8),                                             // multicast
    ]

    /// The well-known NAT64 prefix (RFC 6052): a NAT64 gateway turns
    /// `64:ff9b::a.b.c.d` into a connection to `a.b.c.d`.
    static let nat64 = Block(prefix: [0x00, 0x64, 0xFF, 0x9B] + [UInt8](repeating: 0, count: 8), bits: 96)

    /// Whether `text` is an IP address that is globally reachable; nil when
    /// it is not an IP address at all.
    static func isGlobal(_ text: String) -> Bool? {
        let address = text.split(separator: "%", maxSplits: 1).first.map(String.init) ?? text
        if let v4 = IPv4Address(address) {
            return isGlobal(ipv4: [UInt8](v4.rawValue))
        }
        guard let v6 = IPv6Address(address) else { return nil }
        if let mapped = v6.asIPv4 { return isGlobal(ipv4: [UInt8](mapped.rawValue)) }
        let bytes = [UInt8](v6.rawValue)
        if nat64.contains(bytes) { return isGlobal(ipv4: Array(bytes.suffix(4))) }
        return !ipv6.contains { $0.contains(bytes) }
    }

    private static func isGlobal(ipv4 bytes: [UInt8]) -> Bool {
        !ipv4.contains { $0.contains(bytes) }
    }
}
