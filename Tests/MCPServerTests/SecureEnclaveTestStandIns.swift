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
// ABOUTME: Software stand-ins for the Secure Enclave keys, for the virtual Macs of CI, which have no Secure Enclave.
// ABOUTME: An ACME account key in memory, and a device key in the stored form an older version's software fallback left.

import CryptoKit
import Foundation
@testable import mirroir_mcp

/// A software key signs ES256 the same way an Enclave key does; tests that need no Enclave use it.
extension P256.Signing.PrivateKey: ACMEAccountKey {}

/// Account keys in memory, one per directory, with a record of which accounts were confirmed.
/// Stands in for `ACMEAccountKeys`, whose keys need a Secure Enclave that CI's virtual Macs lack.
final class SoftwareAccountKeys: ACMEAccountKeyStoring, @unchecked Sendable {
    // @unchecked Sendable: every property is guarded by `lock`.
    private let lock = NSLock()
    private var keys: [URL: P256.Signing.PrivateKey] = [:]
    private var confirmed: [URL] = []

    var confirmedDirectories: [URL] { lock.withLock { confirmed } }

    func accountKey(for directoryURL: URL) throws -> any ACMEAccountKey {
        lock.withLock {
            if let key = keys[directoryURL] { return key }
            let key = P256.Signing.PrivateKey()
            keys[directoryURL] = key
            return key
        }
    }

    func accountWorks(for directoryURL: URL) {
        lock.withLock { confirmed.append(directoryURL) }
    }
}

/// A device key in the stored form an older version wrote on a Mac without a Secure Enclave:
/// the software kind byte, then the private scalar.
func legacySoftwareDeviceKey() throws -> StoredRelayDeviceKey {
    try StoredRelayDeviceKey(storedForm: Data([StoredRelayDeviceKey.Kind.software.rawValue])
        + P256.Signing.PrivateKey().rawRepresentation)
}
