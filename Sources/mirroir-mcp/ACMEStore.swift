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
// ABOUTME: What ACME keeps on disk under ~/.mirroir-mcp/acme/: one P-256 account key per directory (0600), and a state file
// ABOUTME: with the attempt history, the last error and the next renewal, which `relay status` and doctor read.

import CryptoKit
import Foundation
import HelperLib

/// The account keys and the state of this Mac's certificate.
enum ACMEStore {

    /// `~/.mirroir-mcp/acme`.
    static var defaultDirectory: String {
        PermissionPolicy.globalConfigDir + "/acme"
    }

    static let accountKeyFileName = "account.key"
    static let stateFileName = "state.json"
    /// Hex characters of the directory URL's digest in its folder name.
    private static let digestPrefixLength = 12

    /// The folder of one directory's account: its host and a digest of its URL, so an account
    /// made on a test or staging directory is never sent to another.
    static func accountDirectory(for directoryURL: URL, in directory: String) -> String {
        let digest = SHA256.hash(data: Data(directoryURL.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined().prefix(digestPrefixLength)
        let host = (directoryURL.host ?? "directory").filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
        return directory + "/" + host + "-" + digest
    }

    /// The account key for `directoryURL`, made and stored (mode 0600) the first time.
    ///
    /// - Throws: `ACMEError.storage` when the key file cannot be read, trusted or written.
    static func accountKey(for directoryURL: URL, in directory: String) throws -> P256.Signing.PrivateKey {
        let path = accountDirectory(for: directoryURL, in: directory) + "/" + accountKeyFileName
        do {
            let pem = try PrivateFile.load(path: path, minimumLength: 1)
            guard let scalar = ECPrivateKeyDER.scalar(pem: pem), scalar.curve == .p256 else {
                throw ACMEError.storage("\(path) is not a P-256 key")
            }
            return try P256.Signing.PrivateKey(rawRepresentation: scalar.bytes)
        } catch PrivateFile.LoadError.missing {
            let key = P256.Signing.PrivateKey()
            try write(Data(key.pemRepresentation.utf8), to: path)
            return key
        } catch let error as ACMEError {
            throw error
        } catch {
            throw ACMEError.storage(error.localizedDescription)
        }
    }

    /// Replace `path` atomically with `data`, mode 0600.
    ///
    /// - Throws: `ACMEError.storage`.
    static func write(_ data: Data, to path: String) throws {
        do {
            try PrivateFile.replace(path: path, data: data)
        } catch {
            throw ACMEError.storage("\(path) could not be written: \(error.localizedDescription)")
        }
    }

    /// The certificate's key and chain, written so the watcher of the public listener reloads them:
    /// the key first, then the chain, each atomically and readable by the user alone.
    ///
    /// - Throws: `ACMEError.storage`.
    static func installCertificate(chainPEM: String, keyPEM: String, certificatePath: String,
                                   keyPath: String) throws {
        try write(Data(keyPEM.utf8), to: keyPath)
        try write(Data(chainPEM.utf8), to: certificatePath)
    }
}

/// The certificate manager's last word, kept for `relay status` and doctor. It names hosts,
/// dates and error summaries only: never a key, a token or a nonce.
struct ACMEState: Codable, Equatable, Sendable {
    var directory: String
    var hostname: String
    var attempts: [ACMEAttemptPolicy.Attempt] = []
    var lastError: String?
    var lastErrorAt: Date?
    var lastIssuedAt: Date?
    /// When the certificate served is renewed.
    var nextRenewal: Date?
    /// When the next order may go out, after a failure or at a cap.
    var nextAttempt: Date?

    static func path(in directory: String) -> String {
        directory + "/" + ACMEStore.stateFileName
    }

    /// The state in `directory`, or nil when there is none or it cannot be trusted or read.
    static func load(from directory: String) -> ACMEState? {
        guard let text = try? PrivateFile.load(path: path(in: directory), minimumLength: 1) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(ACMEState.self, from: Data(text.utf8))
    }

    /// Replace the state in `directory`, atomically, mode 0600.
    ///
    /// - Throws: `ACMEError.storage`.
    func save(to directory: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        let data: Data
        do {
            data = try encoder.encode(self)
        } catch {
            throw ACMEError.storage("the ACME state could not be encoded")
        }
        try ACMEStore.write(data, to: Self.path(in: directory))
    }
}
