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
// ABOUTME: Reads the curve and private scalar of an EC key from its PEM: SEC1 (RFC 5915) or PKCS#8 (RFC 5958).
// ABOUTME: Pads a scalar written one byte short (as LibreSSL does) to the curve's size, which CryptoKit's own PEM reader refuses.

import Foundation

/// The private scalar of a P-256 or P-384 key, taken from its DER structure
/// rather than its exact byte layout, so a key whose leading zero byte was
/// dropped when it was written still loads.
enum ECPrivateKeyDER {

    /// The curves served.
    enum Curve: Equatable {
        case p256
        case p384

        /// Bytes in a private scalar of this curve.
        var scalarLength: Int {
            switch self {
            case .p256: return 32
            case .p384: return 48
            }
        }
    }

    /// A private scalar, left-padded to its curve's length.
    struct Scalar: Equatable {
        let curve: Curve
        let bytes: Data
    }

    /// PEM labels of the two key forms read.
    static let sec1Label = "EC PRIVATE KEY"
    static let pkcs8Label = "PRIVATE KEY"

    // DER content of the object identifiers involved (X9.62, SEC 2).
    private static let ecPublicKeyOID: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]
    private static let curveOIDs: [[UInt8]: Curve] = [
        [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]: .p256,
        [0x2B, 0x81, 0x04, 0x00, 0x22]: .p384,
    ]

    private static let sequenceTag: UInt8 = 0x30
    private static let integerTag: UInt8 = 0x02
    private static let octetStringTag: UInt8 = 0x04
    private static let oidTag: UInt8 = 0x06
    /// `[0] parameters` of a SEC1 key.
    private static let parametersTag: UInt8 = 0xA0

    /// The scalar of the first SEC1 or PKCS#8 key block in `pem`, or nil when
    /// there is none, or it is not a P-256 or P-384 key (an RSA key, an
    /// encrypted key).
    static func scalar(pem: String) -> Scalar? {
        if let der = block(sec1Label, in: pem) { return sec1(der, curve: nil) }
        if let der = block(pkcs8Label, in: pem) { return pkcs8(der) }
        return nil
    }

    /// The base64 body of the first `label` block in `pem`, decoded.
    static func block(_ label: String, in pem: String) -> Data? {
        var body: [String]?
        for rawLine in pem.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line == "-----BEGIN \(label)-----" {
                body = []
            } else if line == "-----END \(label)-----", let lines = body {
                return Data(base64Encoded: lines.joined())
            } else if body != nil {
                body?.append(line)
            }
        }
        return nil
    }

    /// `ECPrivateKey ::= SEQUENCE { version 1, privateKey OCTET STRING, [0] curve OPTIONAL, ... }`.
    /// `curve` is the one a PKCS#8 wrapper named, for a SEC1 body that omits it.
    static func sec1(_ der: Data, curve: Curve?) -> Scalar? {
        guard let fields = children(of: [UInt8](der), tag: sequenceTag), fields.count >= 2,
              fields[0].tag == integerTag, fields[0].content == [1],
              fields[1].tag == octetStringTag else { return nil }
        let named = fields.dropFirst(2).first { $0.tag == parametersTag }
            .flatMap { element(at: 0, in: $0.content) }
            .flatMap { $0.tag == oidTag ? curveOIDs[$0.content] : nil }
        guard let chosen = named ?? curve, curve == nil || named == nil || named == curve else { return nil }
        let raw = fields[1].content
        guard !raw.isEmpty, raw.count <= chosen.scalarLength else { return nil }
        return Scalar(curve: chosen, bytes: Data(repeating: 0, count: chosen.scalarLength - raw.count) + raw)
    }

    /// `PrivateKeyInfo ::= SEQUENCE { version 0, AlgorithmIdentifier { ecPublicKey, curve }, privateKey OCTET STRING }`.
    static func pkcs8(_ der: Data) -> Scalar? {
        guard let fields = children(of: [UInt8](der), tag: sequenceTag), fields.count >= 3,
              fields[0].tag == integerTag, fields[0].content == [0],
              let algorithm = children(of: fields[1].bytes, tag: sequenceTag), algorithm.count == 2,
              algorithm[0].tag == oidTag, algorithm[0].content == ecPublicKeyOID,
              algorithm[1].tag == oidTag, let curve = curveOIDs[algorithm[1].content],
              fields[2].tag == octetStringTag else { return nil }
        return sec1(Data(fields[2].content), curve: curve)
    }

    // MARK: - DER

    /// One tag-length-value element: its tag, its content, and its whole encoding.
    struct Element {
        let tag: UInt8
        let content: [UInt8]
        let bytes: [UInt8]
    }

    /// The elements inside `bytes`, which must be exactly one element tagged `tag`.
    static func children(of bytes: [UInt8], tag: UInt8) -> [Element]? {
        guard let outer = element(at: 0, in: bytes), outer.tag == tag, outer.bytes.count == bytes.count else {
            return nil
        }
        var elements: [Element] = []
        var offset = 0
        while offset < outer.content.count {
            guard let next = element(at: offset, in: outer.content) else { return nil }
            elements.append(next)
            offset += next.bytes.count
        }
        return elements
    }

    /// The element starting at `offset`, or nil when it runs past the end or
    /// uses a length form a key never needs (indefinite, more than two bytes).
    static func element(at offset: Int, in bytes: [UInt8]) -> Element? {
        guard offset + 2 <= bytes.count else { return nil }
        let tag = bytes[offset]
        let first = Int(bytes[offset + 1])
        var header = 2
        var length = first
        if first & 0x80 != 0 {
            let count = first & 0x7F
            guard count >= 1, count <= 2, offset + 2 + count <= bytes.count else { return nil }
            length = bytes[(offset + 2)..<(offset + 2 + count)].reduce(0) { $0 << 8 | Int($1) }
            header += count
        }
        let end = offset + header + length
        guard end <= bytes.count else { return nil }
        return Element(tag: tag, content: Array(bytes[(offset + header)..<end]),
                       bytes: Array(bytes[offset..<end]))
    }
}
