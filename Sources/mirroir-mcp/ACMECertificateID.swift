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
// ABOUTME: The ARI certificate identifier of an issued certificate (RFC 9773 section 4.1): its authority key identifier
// ABOUTME: and its serial number, read from the certificate's DER with a bounded reader that fails on anything malformed.

import Foundation

/// Reads `base64url(keyIdentifier) "." base64url(serialNumber)` out of a DER certificate.
enum ACMECertificateID {

    /// id-ce-authorityKeyIdentifier, as encoded OID content.
    private static let authorityKeyIdentifierOID: [UInt8] = [0x55, 0x1D, 0x23]
    /// `[0] keyIdentifier` inside AuthorityKeyIdentifier.
    private static let keyIdentifierTag: UInt8 = 0x80
    /// `[3] extensions` of a TBSCertificate.
    private static let extensionsTag: UInt8 = 0xA3
    /// `[0] version` of a TBSCertificate.
    static let versionTag: UInt8 = 0xA0

    /// The identifier of `certificate` (DER), or nil when it has no authority key identifier or does not parse.
    static func of(_ certificate: [UInt8]) -> String? {
        guard let parts = parts(of: certificate) else { return nil }
        return ACMEJWS.base64url(parts.keyIdentifier) + "." + ACMEJWS.base64url(parts.serial)
    }

    /// The authority key identifier and the serial's content octets.
    static func parts(of certificate: [UInt8]) -> (keyIdentifier: [UInt8], serial: [UInt8])? {
        var outer = DERReader(certificate)
        guard let certificateBody = outer.read(tag: ACMEDER.sequenceTag) else { return nil }
        var certificateReader = DERReader(certificateBody)
        guard let tbs = certificateReader.read(tag: ACMEDER.sequenceTag) else { return nil }
        var fields = DERReader(tbs)
        if fields.peekTag == versionTag { _ = fields.read(tag: versionTag) }
        guard let serial = fields.read(tag: ACMEDER.integerTag), !serial.isEmpty else { return nil }
        // signature, issuer, validity, subject, subjectPublicKeyInfo, then the optional fields.
        for _ in 0..<5 { guard fields.skip() else { return nil } }
        while let tag = fields.peekTag {
            guard tag == extensionsTag else {
                guard fields.skip() else { return nil }
                continue
            }
            guard let wrapped = fields.read(tag: extensionsTag) else { return nil }
            return keyIdentifier(inExtensions: wrapped).map { ($0, serial) }
        }
        return nil
    }

    private static func keyIdentifier(inExtensions wrapped: [UInt8]) -> [UInt8]? {
        var wrapper = DERReader(wrapped)
        guard let list = wrapper.read(tag: ACMEDER.sequenceTag) else { return nil }
        var extensions = DERReader(list)
        while extensions.peekTag != nil {
            guard let item = extensions.read(tag: ACMEDER.sequenceTag) else { return nil }
            var fields = DERReader(item)
            guard let oid = fields.read(tag: ACMEDER.oidTag) else { return nil }
            guard oid == authorityKeyIdentifierOID else { continue }
            if fields.peekTag == ACMEDER.booleanTag { _ = fields.read(tag: ACMEDER.booleanTag) }
            guard let value = fields.read(tag: ACMEDER.octetStringTag) else { return nil }
            var valueReader = DERReader(value)
            guard let identifier = valueReader.read(tag: ACMEDER.sequenceTag) else { return nil }
            var members = DERReader(identifier)
            guard members.peekTag == keyIdentifierTag else { return nil }
            return members.read(tag: keyIdentifierTag)
        }
        return nil
    }

    /// A cursor over DER TLVs that returns nil, never traps, on a short or malformed element.
    struct DERReader {
        private let bytes: [UInt8]
        private var position = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        var peekTag: UInt8? { position < bytes.count ? bytes[position] : nil }

        /// The content of the next element when its tag is `tag`.
        mutating func read(tag: UInt8) -> [UInt8]? {
            guard peekTag == tag, let (start, length) = header() else { return nil }
            position = start + length
            return Array(bytes[start..<(start + length)])
        }

        /// The whole next element, its tag and length included, when its tag is `tag`.
        mutating func element(tag: UInt8) -> [UInt8]? {
            guard peekTag == tag, let (start, length) = header() else { return nil }
            let begin = position
            position = start + length
            return Array(bytes[begin..<position])
        }

        /// Step over the next element.
        mutating func skip() -> Bool {
            guard let (start, length) = header() else { return false }
            position = start + length
            return true
        }

        /// Where the next element's content starts and how long it is.
        private func header() -> (Int, Int)? {
            var cursor = position + 1
            guard cursor < bytes.count else { return nil }
            let first = Int(bytes[cursor])
            cursor += 1
            var length = first
            if first & 0x80 != 0 {
                let count = first & 0x7F
                // Four length bytes are far beyond any certificate.
                guard count > 0, count <= 4, cursor + count <= bytes.count else { return nil }
                length = 0
                for byte in bytes[cursor..<(cursor + count)] { length = length << 8 | Int(byte) }
                cursor += count
            }
            guard length <= bytes.count - cursor else { return nil }
            return (cursor, length)
        }
    }
}
