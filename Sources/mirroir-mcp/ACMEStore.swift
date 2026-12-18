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
// ABOUTME: What ACME keeps on disk under ~/.mirroir-mcp/acme/: one Secure Enclave account key per directory (0600), and a state file
// ABOUTME: with the attempt history, the last error and the next renewal, which `relay status` and doctor read.

import CryptoKit
import Foundation
import HelperLib

/// Where the account keys and the state of this Mac's certificate live.
enum ACMEStore {

    /// `~/.mirroir-mcp/acme`.
    static var defaultDirectory: String {
        PermissionPolicy.globalConfigDir + "/acme"
    }

    /// The account key's file: the Secure Enclave blob in base64, mode 0600.
    static let accountKeyFileName = "account.enclave-key"
    /// The PEM account key an earlier version kept; removed once the account of the Secure
    /// Enclave key works.
    static let legacyAccountKeyFileName = "account.key"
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

/// The account keys in this Mac's Secure Enclave, one per directory, each kept as a blob
/// only this Mac can use in `<account directory>/account.enclave-key`. A directory whose
/// account an earlier version made with a PEM key gets a new account with the new key:
/// the PEM file is removed once that account works, and never read.
struct ACMEAccountKeys: ACMEAccountKeyStoring {

    /// `~/.mirroir-mcp/acme`, or another directory for tests.
    let directory: String

    /// Whether this Mac has a Secure Enclave to make the key in.
    let enclaveAvailable: Bool

    init(directory: String = ACMEStore.defaultDirectory, enclaveAvailable: Bool = SecureEnclaveKey.isAvailable) {
        self.directory = directory
        self.enclaveAvailable = enclaveAvailable
    }

    func path(for directoryURL: URL) -> String {
        ACMEStore.accountDirectory(for: directoryURL, in: directory) + "/" + ACMEStore.accountKeyFileName
    }

    func accountKey(for directoryURL: URL) throws -> any ACMEAccountKey {
        // Before any file is read or written: the key can only live in the Secure Enclave.
        guard enclaveAvailable else { throw SecureEnclaveKey.KeyError.unavailableForCertificates }
        let path = path(for: directoryURL)
        do {
            let text = try PrivateFile.load(path: path, minimumLength: 1)
            guard let blob = Data(base64Encoded: text) else { throw ACMEError.storage("\(path) is not an account key") }
            return try SecureEnclaveKey.load(blob)
        } catch PrivateFile.LoadError.missing {
            let key = try SecureEnclaveKey.make()
            try ACMEStore.write(Data((key.dataRepresentation.base64EncodedString() + "\n").utf8), to: path)
            return key
        } catch let error as ACMEError {
            throw error
        } catch {
            throw ACMEError.storage(error.localizedDescription)
        }
    }

    func accountWorks(for directoryURL: URL) {
        let legacy = ACMEStore.accountDirectory(for: directoryURL, in: directory) + "/"
            + ACMEStore.legacyAccountKeyFileName
        if unlink(legacy) == 0 { DebugLog.persist("acme", "removed the account key file an earlier version kept") }
    }
}

extension SecureEnclave.P256.Signing.PrivateKey: ACMEAccountKey {}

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
