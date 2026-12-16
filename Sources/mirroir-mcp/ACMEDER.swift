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
// ABOUTME: Writes the DER (X.690) values the ACME client needs: sequences, integers, object identifiers, strings, times.
// ABOUTME: Only encoding, only the definite-length forms DER allows, so a certificate or CSR built from it is canonical.

import Foundation

/// DER encoders for the few ASN.1 types a CSR and a challenge certificate use.
enum ACMEDER {

    // Universal tags (X.690 section 8).
    static let booleanTag: UInt8 = 0x01
    static let integerTag: UInt8 = 0x02
    static let bitStringTag: UInt8 = 0x03
    static let octetStringTag: UInt8 = 0x04
    static let nullTag: UInt8 = 0x05
    static let oidTag: UInt8 = 0x06
    static let utf8StringTag: UInt8 = 0x0C
    static let utcTimeTag: UInt8 = 0x17
    static let generalizedTimeTag: UInt8 = 0x18
    static let sequenceTag: UInt8 = 0x30
    static let setTag: UInt8 = 0x31
    /// Context-specific class with the constructed bit, before the tag number.
    static let contextConstructed: UInt8 = 0xA0
    /// Context-specific class, primitive, before the tag number.
    static let contextPrimitive: UInt8 = 0x80

    /// Lengths below this take one byte; longer ones a count byte and big-endian bytes.
    private static let shortLengthLimit = 0x80
    /// UTCTime covers years before this one; GeneralizedTime the rest (RFC 5280 section 4.1.2.5).
    private static let utcTimeLastYear = 2049

    /// A complete TLV: `tag`, the DER length, then `content`.
    static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        [tag] + length(content.count) + content
    }

    /// The DER length octets of `count`.
    static func length(_ count: Int) -> [UInt8] {
        guard count >= shortLengthLimit else { return [UInt8(count)] }
        var bytes: [UInt8] = []
        var rest = count
        while rest > 0 {
            bytes.insert(UInt8(rest & 0xFF), at: 0)
            rest >>= 8
        }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    static func sequence(_ items: [[UInt8]]) -> [UInt8] {
        tlv(sequenceTag, items.flatMap { $0 })
    }

    /// A SET OF, its members sorted by their encodings as DER requires (X.690 section 11.6).
    static func set(_ items: [[UInt8]]) -> [UInt8] {
        tlv(setTag, items.sorted { $0.lexicographicallyPrecedes($1) }.flatMap { $0 })
    }

    /// A non-negative INTEGER from its unsigned big-endian bytes: leading zeros
    /// dropped, one zero added back when the high bit would read as a sign.
    static func unsignedInteger(_ bytes: [UInt8]) -> [UInt8] {
        var content = Array(bytes.drop { $0 == 0 })
        if content.isEmpty { content = [0] }
        if let first = content.first, first & 0x80 != 0 { content.insert(0, at: 0) }
        return tlv(integerTag, content)
    }

    /// A small non-negative INTEGER.
    static func integer(_ value: UInt64) -> [UInt8] {
        var bytes: [UInt8] = []
        var rest = value
        repeat {
            bytes.insert(UInt8(rest & 0xFF), at: 0)
            rest >>= 8
        } while rest > 0
        return unsignedInteger(bytes)
    }

    static func boolean(_ value: Bool) -> [UInt8] {
        tlv(booleanTag, [value ? 0xFF : 0x00])
    }

    static func octetString(_ bytes: [UInt8]) -> [UInt8] {
        tlv(octetStringTag, bytes)
    }

    /// A BIT STRING of whole bytes: no unused bits.
    static func bitString(_ bytes: [UInt8]) -> [UInt8] {
        tlv(bitStringTag, [0] + bytes)
    }

    static func utf8String(_ text: String) -> [UInt8] {
        tlv(utf8StringTag, Array(text.utf8))
    }

    /// An OBJECT IDENTIFIER from its arcs, e.g. `[1, 2, 840, 10045, 4, 3, 2]`.
    /// The first two arcs share one sub-identifier; every sub-identifier is base 128.
    static func objectIdentifier(_ arcs: [UInt64]) -> [UInt8] {
        guard arcs.count >= 2 else { return tlv(oidTag, []) }
        var content = base128(arcs[0] * 40 + arcs[1])
        for arc in arcs.dropFirst(2) { content += base128(arc) }
        return tlv(oidTag, content)
    }

    private static func base128(_ value: UInt64) -> [UInt8] {
        var bytes = [UInt8(value & 0x7F)]
        var rest = value >> 7
        while rest > 0 {
            bytes.insert(UInt8(rest & 0x7F) | 0x80, at: 0)
            rest >>= 7
        }
        return bytes
    }

    /// `[n] EXPLICIT`: the value wrapped in a constructed context tag.
    static func explicit(_ number: UInt8, _ value: [UInt8]) -> [UInt8] {
        tlv(contextConstructed | number, value)
    }

    /// `[n] IMPLICIT` of a primitive value: its content under a context tag.
    static func implicitPrimitive(_ number: UInt8, _ content: [UInt8]) -> [UInt8] {
        tlv(contextPrimitive | number, content)
    }

    /// `[n] IMPLICIT` of a constructed value (a SET OF, a SEQUENCE): its content under a constructed context tag.
    static func implicitConstructed(_ number: UInt8, _ content: [UInt8]) -> [UInt8] {
        tlv(contextConstructed | number, content)
    }

    /// A certificate time: UTCTime through 2049, GeneralizedTime after, both in UTC to the second.
    static func time(_ date: Date) -> [UInt8] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = parts.year ?? 1970
        let rest = [parts.month, parts.day, parts.hour, parts.minute, parts.second]
            .map { String(format: "%02d", $0 ?? 0) }.joined()
        if year <= utcTimeLastYear {
            return tlv(utcTimeTag, Array((String(format: "%02d", year % 100) + rest + "Z").utf8))
        }
        return tlv(generalizedTimeTag, Array((String(format: "%04d", year) + rest + "Z").utf8))
    }
}
