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
// ABOUTME: The relay device key store: keys made in the Secure Enclave only, stored once, loaded back, signed with, deleted.
// ABOUTME: A key in the stored form of an older version's software fallback stands in where the Mac has no Secure Enclave.

import CryptoKit
import XCTest
@testable import mirroir_mcp

/// Stands in for the key files, so a test can damage a stored form.
private final class InMemoryKeyItem: RelayKeyItemStoring, @unchecked Sendable {
    // @unchecked Sendable: `data` is guarded by `lock`.
    private let lock = NSLock()
    private var data: [RelayKeySlot: Data] = [:]

    var stored: Data? { lock.withLock { data[.active] } }
    func overwrite(_ value: Data?) { lock.withLock { data[.active] = value } }

    func read(_ slot: RelayKeySlot) throws -> Data? { lock.withLock { data[slot] } }
    func write(_ value: Data, to slot: RelayKeySlot) throws { lock.withLock { data[slot] = value } }
    func delete(_ slot: RelayKeySlot) throws { lock.withLock { data[slot] = nil } }

    func promoteCandidate() throws {
        lock.withLock {
            guard let candidate = data.removeValue(forKey: .candidate) else { return }
            data[.active] = candidate
        }
    }
}

final class RelayDeviceKeyStoreTests: XCTestCase {

    private let message = Array("the bytes a device signs".utf8)

    /// A store whose keys are made in software, for CI's virtual Macs, which have no Secure Enclave.
    private func storeWithStandInKeys(_ item: any RelayKeyItemStoring) -> RelayDeviceKeyStore {
        RelayDeviceKeyStore(item: item, makeKey: { try legacySoftwareDeviceKey() })
    }

    func testAMacWithoutASecureEnclaveMakesNoKey() throws {
        let item = InMemoryKeyItem()
        let store = RelayDeviceKeyStore(item: item, makeKey: nil)
        XCTAssertFalse(store.canCreateKeys)
        XCTAssertThrowsError(try store.createKey(.active)) {
            XCTAssertEqual($0 as? SecureEnclaveKey.KeyError, .unavailable)
            XCTAssertEqual($0.localizedDescription, "Relay pairing needs a Mac with Apple silicon or a T2 chip, "
                           + "the same Macs iPhone Mirroring needs.")
        }
        XCTAssertNil(item.stored, "nothing is written")
        XCTAssertEqual(RelayDeviceKeyStore().canCreateKeys, SecureEnclave.isAvailable)
    }

    func testAKeyIsStoredBeforeItIsReturnedAndLoadsBack() throws {
        let item = InMemoryKeyItem()
        let store = storeWithStandInKeys(item)
        XCTAssertNil(try store.existingKey(.active))

        let made = try store.createKey(.active)
        XCTAssertNotNil(item.stored, "the key is durable before the first use")
        XCTAssertEqual(made.publicKey.count, RelayTunnelLimits.publicKeySize)
        XCTAssertEqual(made.publicKey.first, RelayTunnelLimits.uncompressedPointPrefix)

        let loaded = try XCTUnwrap(try store.existingKey(.active))
        XCTAssertEqual(loaded.publicKey, made.publicKey)
        let signature = try loaded.signature(for: message)
        XCTAssertEqual(signature.count, RelayTunnelLimits.signatureSize)
        XCTAssertTrue(RelayTunnelSignature.verify(signature: signature, over: message, publicKey: made.publicKey))
    }

    func testASecondKeyIsRefusedUntilTheFirstIsDeleted() throws {
        let store = storeWithStandInKeys(InMemoryKeyItem())
        let first = try store.createKey(.active)
        XCTAssertThrowsError(try store.createKey(.active)) {
            XCTAssertEqual($0 as? RelayDeviceKeyStore.StoreError, .keyExists)
        }
        XCTAssertEqual(try store.existingKey(.active)?.publicKey, first.publicKey, "the refusal changed nothing")
        try store.deleteKey(.active)
        XCTAssertNil(try store.existingKey(.active))
        XCTAssertNotEqual(try store.createKey(.active).publicKey, first.publicKey)
        XCTAssertNoThrow(try storeWithStandInKeys(InMemoryKeyItem()).deleteKey(.active),
                         "deleting when there is no key is not an error")
    }

    func testTheKeyFilesArePrivateDurableAndHoldTwoSlots() throws {
        let directory = NSTemporaryDirectory() + "relay-keys-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let files = RelayKeyFiles(directory: directory)
        let store = storeWithStandInKeys(files)
        XCTAssertNil(try store.existingKey(.active))
        XCTAssertNoThrow(try store.promoteCandidate(), "nothing to promote is not an error")

        let active = try store.createKey(.active)
        let candidate = try store.createKey(.candidate)
        XCTAssertNotEqual(active.publicKey, candidate.publicKey)
        XCTAssertEqual(try store.existingKey(.active)?.publicKey, active.publicKey, "the old key survives a new one")
        for slot in RelayKeySlot.allCases {
            let attributes = try FileManager.default.attributesOfItem(atPath: files.path(of: slot))
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.uint16Value, 0o600)
        }
        let directoryMode = try FileManager.default.attributesOfItem(atPath: directory)[.posixPermissions] as? NSNumber
        XCTAssertEqual(directoryMode?.uint16Value, 0o700)

        try store.promoteCandidate()
        XCTAssertEqual(try store.existingKey(.active)?.publicKey, candidate.publicKey)
        XCTAssertNil(try store.existingKey(.candidate))
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.path(of: .candidate)))

        // A key file another user could read is refused, and so is one that is not a key.
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)],
                                              ofItemAtPath: files.path(of: .active))
        XCTAssertThrowsError(try store.existingKey(.active)) {
            XCTAssertEqual($0 as? PrivateFile.LoadError, .permissionsTooOpen(files.path(of: .active), mode: 0o644))
        }
        try PrivateFile.replace(path: files.path(of: .active), data: Data("not base64 !".utf8))
        XCTAssertThrowsError(try store.existingKey(.active)) {
            XCTAssertEqual($0 as? RelayKeyFiles.FileError, .notBase64(files.path(of: .active)))
        }
        try store.deleteKey(.active)
        XCTAssertNoThrow(try store.deleteKey(.active), "deleting when there is no key is not an error")
        XCTAssertNil(try store.existingKey(.active))
    }

    func testADamagedItemIsRefusedAndNeverQuoted() throws {
        let item = InMemoryKeyItem()
        let store = storeWithStandInKeys(item)
        for damaged in [Data(), Data([0x09, 1, 2, 3]), Data([StoredRelayDeviceKey.Kind.software.rawValue, 0xde, 0xad])] {
            item.overwrite(damaged)
            XCTAssertThrowsError(try store.existingKey(.active)) { error in
                XCTAssertEqual(error as? StoredRelayDeviceKey.KeyError, .malformed)
                XCTAssertFalse(error.localizedDescription.contains("dead"))
            }
        }
    }

    func testASoftwareKeyAnOlderVersionMadeStillLoadsAndSigns() throws {
        let key = try legacySoftwareDeviceKey()
        let form = key.storedForm
        XCTAssertEqual(form.first, StoredRelayDeviceKey.Kind.software.rawValue)
        XCTAssertEqual(form.count, 1 + RelayTunnelLimits.coordinateSize)
        let loaded = try StoredRelayDeviceKey(storedForm: form)
        XCTAssertEqual(loaded.publicKey, key.publicKey)
        XCTAssertFalse(loaded.isInSecureEnclave)
        let signature = try loaded.signature(for: message)
        XCTAssertTrue(RelayTunnelSignature.verify(signature: signature, over: message, publicKey: key.publicKey))
    }

    /// On a Mac with a Secure Enclave the key is made there and its stored
    /// form is a blob, not the scalar; elsewhere the request is refused.
    func testTheSecureEnclaveHoldsTheKeyWhereThereIsOne() throws {
        guard SecureEnclave.isAvailable else {
            XCTAssertThrowsError(try StoredRelayDeviceKey.generate()) {
                XCTAssertEqual($0 as? SecureEnclaveKey.KeyError, .unavailable)
            }
            return
        }
        let key = try StoredRelayDeviceKey.generate()
        XCTAssertEqual(key.kind, .secureEnclave)
        XCTAssertTrue(key.isInSecureEnclave)
        let store = RelayDeviceKeyStore(item: InMemoryKeyItem())
        XCTAssertTrue(store.canCreateKeys)
        XCTAssertNil(try store.storedKey(.active))
        XCTAssertEqual(try XCTUnwrap(store.createKey(.active) as? StoredRelayDeviceKey).kind, .secureEnclave)
        let loaded = try StoredRelayDeviceKey(storedForm: key.storedForm)
        XCTAssertEqual(loaded.publicKey, key.publicKey)
        XCTAssertGreaterThan(key.storedForm.count, 1 + RelayTunnelLimits.coordinateSize,
                             "a Secure Enclave blob, not a 32-byte scalar")
        let signature = try loaded.signature(for: message)
        XCTAssertTrue(RelayTunnelSignature.verify(signature: signature, over: message, publicKey: key.publicKey))
    }

    func testTheHandshakeSignsWithAStoredKey() throws {
        let store = storeWithStandInKeys(InMemoryKeyItem())
        let key = try store.createKey(.active)
        var relay = TestRelay()
        var session = RelayTunnelSession(
            config: .init(relayHostname: TestRelay.hostname, enrolmentToken: TestRelay.token, agent: "test/1",
                          proxyHeader: false),
            key: key)
        guard case .send(.hello(let hello))? = session.handle(.opened, now: 0).first,
              case .send(.auth(let auth))? = session.handle(
                .binary(try RelayTunnelCodec.encode(relay.challenge)), now: 0).first else {
            return XCTFail("no HELLO or AUTH")
        }
        XCTAssertEqual(relay.answer(hello: hello, auth: auth), .ready(relay.limits))
    }
}
