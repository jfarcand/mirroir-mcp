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
// ABOUTME: The record of every certificate key this Mac made or installed for its relay hostname, by SPKI SHA-256, in
// ABOUTME: ~/.mirroir-mcp/acme/certificate-keys.json (0600, flushed to disk), which the certificate watch reads as "ours".

import CryptoKit
import Foundation
import Security

/// The SubjectPublicKeyInfo digests of this Mac's certificate keys. A key is recorded before its
/// certificate request leaves the Mac, so a certificate logged mid-order is already known.
enum CertificateKeyLedger {

    static let fileName = "certificate-keys.json"

    /// Where a key came from.
    enum Source: String, Codable, Sendable {
        /// Made by serve for an ACME order, recorded before the request was sent.
        case ordered
        /// Read from the certificate installed for the public listener.
        case installed
    }

    /// One key.
    struct Entry: Codable, Equatable, Sendable {
        let hostname: String
        /// SHA-256 of the DER SubjectPublicKeyInfo, lowercase hex: Cert Spotter's `pubkey_sha256`.
        let spkiSHA256: String
        let source: Source
        let recordedAt: Date
    }

    /// The file's content.
    struct Record: Codable, Equatable, Sendable {
        var keys: [Entry] = []
    }

    /// Serializes the read-modify-write of the file between the certificate manager and the watch.
    private static let lock = NSLock()

    static func path(in directory: String) -> String {
        directory + "/" + fileName
    }

    /// The SPKI SHA-256 of `key`, lowercase hex.
    static func spkiSHA256(of key: P256.Signing.PublicKey) -> String {
        hex(SHA256.hash(data: key.derRepresentation))
    }

    /// The SPKI SHA-256 of the certificate `der`, lowercase hex, or nil when it does not parse.
    static func spkiSHA256(ofCertificate der: [UInt8]) -> String? {
        subjectPublicKeyInfo(of: der).map { hex(SHA256.hash(data: Data($0))) }
    }

    /// The DER SubjectPublicKeyInfo of the certificate `der`, tag and length included.
    static func subjectPublicKeyInfo(of der: [UInt8]) -> [UInt8]? {
        var outer = ACMECertificateID.DERReader(der)
        guard let certificate = outer.read(tag: ACMEDER.sequenceTag) else { return nil }
        var certificateReader = ACMECertificateID.DERReader(certificate)
        guard let tbs = certificateReader.read(tag: ACMEDER.sequenceTag) else { return nil }
        var fields = ACMECertificateID.DERReader(tbs)
        if fields.peekTag == ACMECertificateID.versionTag { _ = fields.read(tag: ACMECertificateID.versionTag) }
        // serial, signature, issuer, validity, subject, then subjectPublicKeyInfo.
        for _ in 0..<5 { guard fields.skip() else { return nil } }
        return fields.element(tag: ACMEDER.sequenceTag)
    }

    /// The record in `directory`: empty when there is none.
    ///
    /// - Throws: `CertificateWatchError.keyRecord` when a file is there but cannot be trusted or read.
    static func load(from directory: String) throws -> Record {
        let text: String
        do {
            text = try PrivateFile.load(path: path(in: directory), minimumLength: 0)
        } catch PrivateFile.LoadError.missing {
            return Record()
        } catch {
            throw CertificateWatchError.keyRecord(error.localizedDescription)
        }
        guard !text.isEmpty else { return Record() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        do {
            return try decoder.decode(Record.self, from: Data(text.utf8))
        } catch {
            throw CertificateWatchError.keyRecord("\(path(in: directory)) is not a key record")
        }
    }

    /// The keys recorded for `hostname`.
    ///
    /// - Throws: `CertificateWatchError.keyRecord`.
    static func keys(for hostname: String, in directory: String) throws -> Set<String> {
        let wanted = hostname.lowercased()
        return Set(try load(from: directory).keys.filter { $0.hostname.lowercased() == wanted }.map(\.spkiSHA256))
    }

    /// Add `spkiSHA256` for `hostname` unless it is there, and flush the file to disk before returning.
    ///
    /// - Returns: Whether it was added.
    /// - Throws: `CertificateWatchError.keyRecord` when the record cannot be read, `ACMEError.storage` when it
    ///   cannot be written.
    @discardableResult
    static func record(_ spkiSHA256: String, hostname: String, source: Source, at date: Date,
                       in directory: String) throws -> Bool {
        try lock.withLock {
            var record = try load(from: directory)
            let wanted = hostname.lowercased()
            guard !record.keys.contains(where: { $0.spkiSHA256 == spkiSHA256 && $0.hostname.lowercased() == wanted })
            else { return false }
            record.keys.append(Entry(hostname: wanted, spkiSHA256: spkiSHA256, source: source, recordedAt: date))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .secondsSince1970
            let data: Data
            do {
                data = try encoder.encode(record)
            } catch {
                throw ACMEError.storage("the certificate key record could not be encoded")
            }
            // PrivateFile.replace flushes the bytes with fsync before the rename.
            try ACMEStore.write(data, to: path(in: directory))
            return true
        }
    }

    /// Record the key of the certificate at `certificatePath` when it names `hostname`.
    ///
    /// - Returns: Whether a key was added; false when there is no such certificate or it was known.
    /// - Throws: what `record` throws.
    @discardableResult
    static func recordInstalled(certificatePath: String, hostname: String, at date: Date,
                                in directory: String) throws -> Bool {
        guard let leaf = installedLeaf(certificatePath: certificatePath, hostname: hostname),
              let digest = spkiSHA256(ofCertificate: Array(SecCertificateCopyData(leaf) as Data)) else { return false }
        return try record(digest, hostname: hostname, source: .installed, at: date, in: directory)
    }

    /// When the certificate at `certificatePath` starts being valid, when it names `hostname`; nil otherwise.
    static func installedNotBefore(certificatePath: String, hostname: String) -> Date? {
        installedLeaf(certificatePath: certificatePath, hostname: hostname).flatMap(TLSListener.notBefore)
    }

    /// The leaf of the chain at `certificatePath`, when there is one and it names `hostname`.
    private static func installedLeaf(certificatePath: String, hostname: String) -> SecCertificate? {
        guard let pem = try? String(contentsOfFile: certificatePath, encoding: .utf8),
              let leaf = (try? TLSIdentityLoader.parseCertificates(pem))?.first,
              TLSListener.covers(leaf, host: hostname) else { return nil }
        return leaf
    }

    private static func hex<D: Sequence>(_ bytes: D) -> String where D.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}
