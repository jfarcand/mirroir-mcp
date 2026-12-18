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
// ABOUTME: The relay device key: a P-256 signing key made in the Secure Enclave; a software key an older version made still loads.
// ABOUTME: Its stored form lives in a private file under ~/.mirroir-mcp/relay/; key bytes are never logged or printed.

import CryptoKit
import Foundation
import HelperLib

/// A device key loaded from its stored form.
struct StoredRelayDeviceKey: RelayDeviceKey, @unchecked Sendable {
    // @unchecked Sendable: CryptoKit keys are immutable values.

    /// Where the private key lives. The raw value is the first byte of the stored form.
    enum Kind: UInt8, Sendable {
        /// The bytes are a blob only this Mac's Secure Enclave can use.
        case secureEnclave = 0x01
        /// The bytes are the private scalar: a key an older version made on a Mac without a
        /// Secure Enclave. It still signs, and doctor asks for a new pairing.
        case software = 0x02
    }

    /// Why a stored form cannot be used.
    enum KeyError: LocalizedError, Equatable {
        case malformed
        case unusable(String)

        var errorDescription: String? {
            switch self {
            case .malformed:
                return "The stored relay device key is not in a form this version reads."
            case .unusable(let detail):
                return "The relay device key cannot be used on this Mac (\(detail))."
            }
        }
    }

    private enum Material {
        case secureEnclave(SecureEnclave.P256.Signing.PrivateKey)
        case software(P256.Signing.PrivateKey)
    }

    private let material: Material
    let kind: Kind
    let publicKey: [UInt8]

    /// A new key in the Secure Enclave.
    ///
    /// - Throws: `SecureEnclaveKey.KeyError` on a Mac without one, or when it refuses.
    static func generate() throws -> StoredRelayDeviceKey {
        StoredRelayDeviceKey(.secureEnclave(try SecureEnclaveKey.make()))
    }

    /// The key whose stored form is `data`.
    ///
    /// - Throws: `KeyError`.
    init(storedForm data: Data) throws {
        guard let first = data.first, let kind = Kind(rawValue: first) else { throw KeyError.malformed }
        let bytes = data.dropFirst()
        do {
            switch kind {
            case .secureEnclave:
                self.init(.secureEnclave(try SecureEnclaveKey.load(Data(bytes))))
            case .software:
                self.init(.software(try P256.Signing.PrivateKey(rawRepresentation: Data(bytes))))
            }
        } catch {
            // The error is CryptoKit's own; it never quotes key bytes.
            throw kind == .software ? KeyError.malformed : KeyError.unusable("\(error)")
        }
    }

    private init(_ material: Material) {
        self.material = material
        switch material {
        case .secureEnclave(let key):
            kind = .secureEnclave
            publicKey = Array(key.publicKey.x963Representation)
        case .software(let key):
            kind = .software
            publicKey = Array(key.publicKey.x963Representation)
        }
    }

    /// What the key file holds: the kind byte, then the Secure Enclave
    /// blob or the private scalar.
    var storedForm: Data {
        switch material {
        case .secureEnclave(let key): return Data([Kind.secureEnclave.rawValue]) + key.dataRepresentation
        case .software(let key): return Data([Kind.software.rawValue]) + key.rawRepresentation
        }
    }

    var isInSecureEnclave: Bool { kind == .secureEnclave }

    func signature(for bytes: [UInt8]) throws -> [UInt8] {
        switch material {
        case .secureEnclave(let key): return Array(try key.signature(for: Data(bytes)).rawRepresentation)
        case .software(let key): return Array(try key.signature(for: Data(bytes)).rawRepresentation)
        }
    }
}

/// The device key store of `relay enroll` and `serve --relay`.
struct RelayDeviceKeyStore: RelayDeviceKeyStoring {

    /// Why the store refuses.
    enum StoreError: LocalizedError, Equatable {
        case keyExists

        var errorDescription: String? {
            switch self {
            case .keyExists: return "A relay device key exists already."
            }
        }
    }

    let item: any RelayKeyItemStoring
    /// Makes a new key; nil on a Mac without a Secure Enclave, where no key is made.
    private let makeKey: (@Sendable () throws -> StoredRelayDeviceKey)?

    /// - Parameter makeKey: Makes a new key: in this Mac's Secure Enclave by default, and
    ///   nil on a Mac without one.
    init(item: any RelayKeyItemStoring = RelayKeyFiles(),
         makeKey: (@Sendable () throws -> StoredRelayDeviceKey)? =
            RelayDeviceKeyStore.enclaveKeyMaker) {
        self.item = item
        self.makeKey = makeKey
    }

    var canCreateKeys: Bool { makeKey != nil }

    /// Makes keys in this Mac's Secure Enclave; nil on a Mac without one.
    static var enclaveKeyMaker: (@Sendable () throws -> StoredRelayDeviceKey)? {
        guard SecureEnclaveKey.isAvailable else { return nil }
        return { try StoredRelayDeviceKey.generate() }
    }

    /// The one line that asks a Mac whose device key is a software key to pair again,
    /// which makes its new key in the Secure Enclave.
    static func pairAgainLine(relayURL: String) -> String {
        "This Mac's relay device key is not in the Secure Enclave: pair again with "
            + "`mirroir-mcp relay enroll --relay \(relayURL) --new-key`."
    }

    func existingKey(_ slot: RelayKeySlot) throws -> (any RelayDeviceKey)? {
        try storedKey(slot)
    }

    /// The stored key with its kind, for `relay status`.
    func storedKey(_ slot: RelayKeySlot) throws -> StoredRelayDeviceKey? {
        try item.read(slot).map { try StoredRelayDeviceKey(storedForm: $0) }
    }

    func createKey(_ slot: RelayKeySlot) throws -> any RelayDeviceKey {
        guard let makeKey else { throw SecureEnclaveKey.KeyError.unavailable }
        guard try item.read(slot) == nil else { throw StoreError.keyExists }
        let key = try makeKey()
        try item.write(key.storedForm, to: slot)
        return key
    }

    func deleteKey(_ slot: RelayKeySlot) throws {
        try item.delete(slot)
    }

    func promoteCandidate() throws {
        try item.promoteCandidate()
    }
}

extension RelayDeviceKeyStoring {

    /// What a Mac whose device key is not in the Secure Enclave is told: to pair again, which
    /// makes the new key there, or, on a Mac without one, why it cannot.
    func keyReplacementAdvice(relayURL: String) -> String {
        canCreateKeys ? RelayDeviceKeyStore.pairAgainLine(relayURL: relayURL) : SecureEnclaveKey.unavailableMessage
    }

    /// The key whose thumbprint an enrolment record names. A candidate that
    /// the record names is promoted first: the enrolment that made it was
    /// accepted, and only the last step of `--new-key` is missing.
    ///
    /// - Throws: what the store throws.
    func enrolledKey(thumbprint: String) throws -> (any RelayDeviceKey)? {
        if let candidate = try existingKey(.candidate), RelayTunnelSignature.thumbprintText(of: candidate) == thumbprint {
            try promoteCandidate()
        }
        guard let active = try existingKey(.active),
              RelayTunnelSignature.thumbprintText(of: active) == thumbprint else { return nil }
        return active
    }
}

/// The device keys' files: `device-key` for the active key and
/// `device-key.next` for the candidate, each the stored form in base64, mode
/// 0600 in the 0700 directory of the enrolment record.
///
/// A file, not a Keychain item: macOS ties a login-Keychain item to the code
/// hash of the program that made it when that program has no Apple team
/// identifier, so the next build of mirroir-mcp could not read its own key.
/// The key itself stays in the Secure Enclave: the file holds a blob that is
/// useless on any other Mac.
struct RelayKeyFiles: RelayKeyItemStoring {

    /// The file names of the two slots.
    static let activeFileName = "device-key"
    static let candidateFileName = "device-key.next"

    /// A key file that cannot be used.
    enum FileError: LocalizedError, Equatable {
        case notBase64(String)
        case notWritten(String)

        var errorDescription: String? {
            switch self {
            case .notBase64(let path):
                return "\(path) is not a relay device key; run `mirroir-mcp relay enroll` again."
            case .notWritten(let path):
                return "\(path) could not be written or removed."
            }
        }
    }

    /// The directory of the enrolment record.
    let directory: String

    init(directory: String = RelayEnrolmentStore.defaultDirectory) {
        self.directory = directory
    }

    func path(of slot: RelayKeySlot) -> String {
        switch slot {
        case .active: return directory + "/" + Self.activeFileName
        case .candidate: return directory + "/" + Self.candidateFileName
        }
    }

    func read(_ slot: RelayKeySlot) throws -> Data? {
        let path = path(of: slot)
        let text: String
        do {
            text = try PrivateFile.load(path: path, minimumLength: 1)
        } catch PrivateFile.LoadError.missing {
            return nil
        }
        guard let data = Data(base64Encoded: text) else { throw FileError.notBase64(path) }
        return data
    }

    func write(_ data: Data, to slot: RelayKeySlot) throws {
        try PrivateFile.replace(path: path(of: slot), data: Data((data.base64EncodedString() + "\n").utf8))
    }

    func delete(_ slot: RelayKeySlot) throws {
        let path = path(of: slot)
        guard unlink(path) == 0 || errno == ENOENT else { throw FileError.notWritten(path) }
    }

    func promoteCandidate() throws {
        let candidate = path(of: .candidate)
        guard rename(candidate, path(of: .active)) == 0 || errno == ENOENT else {
            throw FileError.notWritten(candidate)
        }
    }
}
