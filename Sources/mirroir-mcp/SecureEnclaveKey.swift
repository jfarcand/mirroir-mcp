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
// ABOUTME: Makes and loads the P-256 signing keys the relay uses in this Mac's Secure Enclave: the device key and the ACME account key.
// ABOUTME: Each key is usable on this Mac only, from the first unlock on, with no user presence, so serve signs unattended.

import CryptoKit
import Foundation
import Security

/// The Secure Enclave keys of the relay. A key's stored form is a blob only this Mac's
/// Secure Enclave can use; the private key never leaves it.
enum SecureEnclaveKey {

    /// Why a Secure Enclave key cannot be made or used.
    enum KeyError: LocalizedError, Equatable {
        /// This Mac has no Secure Enclave.
        case unavailable
        /// This Mac has no Secure Enclave, and ACME needs one for the account key.
        case unavailableForCertificates
        /// The Secure Enclave refused; the detail is the system's own, which never quotes key bytes.
        case refused(String)

        var errorDescription: String? {
            switch self {
            case .unavailable: return SecureEnclaveKey.unavailableMessage
            case .unavailableForCertificates: return SecureEnclaveKey.unavailableForCertificatesMessage
            case .refused(let detail): return "The Secure Enclave refused the key (\(detail))."
            }
        }
    }

    /// What a Mac without a Secure Enclave is told, at enrolment and by doctor.
    static let unavailableMessage =
        "Relay pairing needs a Mac with Apple silicon or a T2 chip, the same Macs iPhone Mirroring needs."

    /// What a Mac without a Secure Enclave is told when serve would obtain its certificate by ACME,
    /// whose account key is kept there.
    static let unavailableForCertificatesMessage =
        "Obtaining the certificate by ACME needs a Mac with Apple silicon or a T2 chip, "
            + "the same Macs iPhone Mirroring needs."

    /// Whether this Mac has a Secure Enclave.
    static var isAvailable: Bool { SecureEnclave.isAvailable }

    /// How a key may be used, fixed when it is made: on this Mac only, and from the first
    /// unlock after a restart on, so `serve` signs while the screen is locked. No user
    /// presence is asked for: serve runs with nobody at the Mac.
    ///
    /// - Throws: `KeyError.refused` when the system cannot make it.
    static func accessControl() throws -> SecAccessControl {
        var failure: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, &failure) else {
            throw KeyError.refused(failure.map { CFErrorCopyDescription($0.takeRetainedValue()) as String }
                                   ?? "no access control")
        }
        return access
    }

    /// A new key in the Secure Enclave, with `accessControl()`.
    ///
    /// - Throws: `KeyError.unavailable` on a Mac without one, `KeyError.refused` when it refuses.
    static func make() throws -> SecureEnclave.P256.Signing.PrivateKey {
        guard isAvailable else { throw KeyError.unavailable }
        let access = try accessControl()
        do {
            return try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
        } catch {
            throw KeyError.refused("\(error)")
        }
    }

    /// The key whose stored form is `blob`.
    ///
    /// - Throws: `KeyError.refused` when this Mac's Secure Enclave cannot use it.
    static func load(_ blob: Data) throws -> SecureEnclave.P256.Signing.PrivateKey {
        do {
            return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob)
        } catch {
            throw KeyError.refused("\(error)")
        }
    }
}
