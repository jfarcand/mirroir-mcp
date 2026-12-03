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
// ABOUTME: Tests for the owner key and its authenticator: format, normalization, the stored hash file, rotation and the brake.
// ABOUTME: Every case runs in a temporary directory; the user's own ~/.mirroir-mcp is never touched.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class OwnerKeyTests: XCTestCase {

    private var directory = ""

    override func setUpWithError() throws {
        directory = NSTemporaryDirectory() + "owner-key-" + UUID().uuidString
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: directory)
    }

    func testAKeyIs128BitsOfBase32InGroupsOfFour() {
        let key = OwnerKey.generate()
        let groups = key.split(separator: "-")
        XCTAssertEqual(groups.count, 7)
        XCTAssertTrue(groups.dropLast().allSatisfy { $0.count == 4 })
        XCTAssertEqual(groups.last?.count, 2, "26 characters carry 128 bits")
        XCTAssertTrue(key.replacingOccurrences(of: "-", with: "").allSatisfy(OwnerKey.alphabet.contains))
        XCTAssertNotEqual(key, OwnerKey.generate())
    }

    func testTypedKeysMatchWhateverTheirCaseDashesAndSpaces() {
        let key = "ABCD-EFGH-2345-67AB-CDEF-GHIJ-KL"
        let stored = OwnerKey.hash(key)
        XCTAssertTrue(OwnerKey.matches(typed: key, storedHash: stored))
        XCTAssertTrue(OwnerKey.matches(typed: "abcd efgh 2345 67ab cdef ghij kl", storedHash: stored))
        XCTAssertTrue(OwnerKey.matches(typed: "ABCDEFGH234567ABCDEFGHIJKL\n", storedHash: stored))
        XCTAssertFalse(OwnerKey.matches(typed: "ABCD-EFGH-2345-67AB-CDEF-GHIJ-KM", storedHash: stored))
        XCTAssertFalse(OwnerKey.matches(typed: "", storedHash: stored))
    }

    func testOnlyTheHashIsStoredMode600() throws {
        let key = OwnerKey.generate()
        XCTAssertFalse(OwnerKey.exists(in: directory))
        try OwnerKey.store(key, in: directory)
        XCTAssertTrue(OwnerKey.exists(in: directory))
        let contents = try String(contentsOfFile: OwnerKey.path(in: directory), encoding: .utf8)
        XCTAssertFalse(contents.contains(OwnerKey.normalized(key)))
        XCTAssertEqual(try OwnerKey.storedHash(in: directory), OwnerKey.hash(key))
        let mode = try FileManager.default.attributesOfItem(atPath: OwnerKey.path(in: directory))[.posixPermissions]
        XCTAssertEqual(mode as? Int, 0o600)
    }

    func testAHashFileOthersCanReadIsRefused() throws {
        try OwnerKey.store(OwnerKey.generate(), in: directory)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: OwnerKey.path(in: directory))
        XCTAssertThrowsError(try OwnerKey.storedHash(in: directory))
    }

    // MARK: - The authenticator

    private func authenticate(_ authenticator: OwnerKeyAuthenticator, _ key: String) -> OwnerAuthentication {
        authenticator.authenticate([OwnerKeyAuthenticator.fieldName: key], peer: PeerAddress(host: "192.0.2.1"))
    }

    func testTheAuthenticatorNamesTheFixWhenNoKeyExists() {
        let authenticator = OwnerKeyAuthenticator(directory: directory)
        guard case .unavailable(let reason) = authenticate(authenticator, "anything") else {
            return XCTFail("no key, no owner")
        }
        XCTAssertTrue(reason.contains("mirroir-mcp auth owner-key"), reason)
        XCTAssertEqual(authenticator.formFields.map(\.name), [OwnerKeyAuthenticator.fieldName])
    }

    func testTheAuthenticatorReadsTheHashOnEveryAttemptSoARotationTakesEffect() throws {
        let first = OwnerKey.generate()
        try OwnerKey.store(first, in: directory)
        let authenticator = OwnerKeyAuthenticator(directory: directory, throttles: Self.throttles {
            AuthThrottle(baseDelay: 0, maxDelay: 0, maxPending: 1)
        })
        XCTAssertEqual(authenticate(authenticator, first), .owner)
        let second = OwnerKey.generate()
        try OwnerKey.store(second, in: directory)
        XCTAssertEqual(authenticate(authenticator, first), .refused)
        XCTAssertEqual(authenticate(authenticator, second), .owner)
    }

    func testAWrongKeyHoldsBackTheNextAttemptInsteadOfSleeping() throws {
        let key = OwnerKey.generate()
        try OwnerKey.store(key, in: directory)
        let authenticator = OwnerKeyAuthenticator(directory: directory, throttles: Self.throttles {
            AuthThrottle(baseDelay: 2, maxDelay: 2, maxPending: 1, now: { 1_000 })
        })
        let started = Date()
        XCTAssertEqual(authenticate(authenticator, "wrong"), .refused)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1, "the failure is answered at once")
        XCTAssertEqual(authenticate(authenticator, key), .throttled(retryAfter: 2),
                       "even the right key waits out the failure delay")
    }

    func testRepeatedWrongKeysLockTheFormOut() throws {
        try OwnerKey.store(OwnerKey.generate(), in: directory)
        let authenticator = OwnerKeyAuthenticator(directory: directory, throttles: Self.throttles {
            AuthThrottle(baseDelay: 0, maxDelay: 0, lockoutThreshold: 2, lockoutSeconds: 60, maxPending: 1)
        })
        XCTAssertEqual(authenticate(authenticator, "a"), .refused)
        XCTAssertEqual(authenticate(authenticator, "b"), .refused)
        XCTAssertEqual(authenticate(authenticator, "c"), .throttled(retryAfter: 60))
    }

    func testWrongKeysFromOneAddressDoNotThrottleAnother() throws {
        let key = OwnerKey.generate()
        try OwnerKey.store(key, in: directory)
        let authenticator = OwnerKeyAuthenticator(directory: directory, throttles: Self.throttles {
            AuthThrottle(baseDelay: 30, maxDelay: 30, lockoutThreshold: 2, lockoutSeconds: 600, maxPending: 1,
                         now: { 1_000 })
        })
        let stranger = PeerAddress(host: "198.51.100.7")
        let owner = PeerAddress(host: "203.0.113.9")
        XCTAssertEqual(authenticator.authenticate([OwnerKeyAuthenticator.fieldName: "a"], peer: stranger), .refused)
        XCTAssertEqual(authenticator.authenticate([OwnerKeyAuthenticator.fieldName: "b"], peer: stranger),
                       .throttled(retryAfter: 30))
        XCTAssertEqual(authenticator.authenticate([OwnerKeyAuthenticator.fieldName: key], peer: owner), .owner,
                       "a stranger's wrong keys never hold back the owner's address")
    }

    func testOneIPv6NetworkSharesOneBrake() throws {
        try OwnerKey.store(OwnerKey.generate(), in: directory)
        let authenticator = OwnerKeyAuthenticator(directory: directory, throttles: Self.throttles {
            AuthThrottle(baseDelay: 30, maxDelay: 30, maxPending: 1, now: { 1_000 })
        })
        let first = PeerAddress(host: "2001:db8:1:2::1")
        let sibling = PeerAddress(host: "2001:db8:1:2::ffff")
        XCTAssertEqual(authenticator.authenticate([OwnerKeyAuthenticator.fieldName: "a"], peer: first), .refused)
        XCTAssertEqual(authenticator.authenticate([OwnerKeyAuthenticator.fieldName: "b"], peer: sibling),
                       .throttled(retryAfter: 30), "another address of the same /64 is the same host")
    }

    func testTheBrakesForgetTheLeastRecentlyUsedAddressPastTheirCap() {
        let throttles = PeerAuthThrottles(maxPeers: 2) { AuthThrottle(baseDelay: 0, maxDelay: 0, maxPending: 1) }
        let first = throttles.throttle(for: PeerAddress(host: "192.0.2.1"))
        _ = throttles.throttle(for: PeerAddress(host: "192.0.2.2"))
        XCTAssertTrue(throttles.throttle(for: PeerAddress(host: "192.0.2.1")) === first, "the same brake is kept")
        _ = throttles.throttle(for: PeerAddress(host: "192.0.2.3"))
        XCTAssertEqual(throttles.trackedCount, 2)
        XCTAssertTrue(throttles.throttle(for: PeerAddress(host: "192.0.2.1")) === first,
                      "the address used last survives; 192.0.2.2 was forgotten")
    }

    func testTheStandardLockoutLastsSecondsNotMinutes() {
        XCTAssertLessThanOrEqual(TimingConstants.oauthOwnerKeyLockoutMaxSeconds, 60)
        XCTAssertLessThanOrEqual(TimingConstants.oauthOwnerKeyLockoutSeconds,
                                 TimingConstants.oauthOwnerKeyLockoutMaxSeconds)
    }

    /// A brake per address, each made by `make`.
    private static func throttles(_ make: @escaping @Sendable () -> AuthThrottle) -> PeerAuthThrottles {
        PeerAuthThrottles(maxPeers: 16, make: make)
    }

    func testTheStandardBrakeAllowsOneAttemptAtATime() {
        let throttle = OwnerKeyAuthenticator.standardThrottle()
        XCTAssertEqual(throttle.begin(), .admitted)
        guard case .refused(_, let retryAfter) = throttle.begin() else { return XCTFail("one at a time") }
        XCTAssertEqual(retryAfter, AuthThrottle.minimumRetryAfter)
        throttle.end(.succeeded)
    }
}
