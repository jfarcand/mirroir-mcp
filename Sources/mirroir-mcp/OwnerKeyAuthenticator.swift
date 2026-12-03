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
// ABOUTME: Checks the owner key typed on the authorize page against its stored hash, behind a failure brake per address.
// ABOUTME: The hash is read on every attempt, so `auth owner-key --rotate` takes effect without restarting serve.

import Foundation
import HelperLib

/// The local `OwnerAuthenticating`: the owner proves themselves with the key
/// `mirroir-mcp auth owner-key` printed. Wrong keys feed the `AuthThrottle`
/// of the address they came from, which allows one attempt at a time; a
/// failure holds that slot for its delay, so the next guess from that address
/// is answered 429 instead of being slept on. Another address has its own
/// brake, so a stranger's wrong keys never lock the owner out.
struct OwnerKeyAuthenticator: OwnerAuthenticating {

    /// The form field the key is typed into.
    static let fieldName = "owner_key"

    let directory: String
    let throttles: PeerAuthThrottles

    /// - Parameters:
    ///   - directory: The OAuth state directory holding the key's hash.
    ///   - throttles: The brake of each address.
    init(directory: String, throttles: PeerAuthThrottles = OwnerKeyAuthenticator.standardThrottles()) {
        self.directory = directory
        self.throttles = throttles
    }

    /// One `standardThrottle` per address, for at most
    /// `oauthOwnerKeyMaxTrackedPeers` addresses at once.
    static func standardThrottles() -> PeerAuthThrottles {
        PeerAuthThrottles(maxPeers: TimingConstants.oauthOwnerKeyMaxTrackedPeers) { standardThrottle() }
    }

    /// One address's owner-key brake: its own counts and constants, not the VNC password's.
    static func standardThrottle() -> AuthThrottle {
        AuthThrottle(
            baseDelay: Double(TimingConstants.oauthOwnerKeyFailureBaseDelayMs) / 1000,
            maxDelay: Double(TimingConstants.oauthOwnerKeyFailureMaxDelayMs) / 1000,
            lockoutThreshold: TimingConstants.oauthOwnerKeyLockoutThreshold,
            lockoutSeconds: TimeInterval(TimingConstants.oauthOwnerKeyLockoutSeconds),
            maxLockoutSeconds: TimeInterval(TimingConstants.oauthOwnerKeyLockoutMaxSeconds),
            maxPending: TimingConstants.oauthOwnerKeyMaxPending,
            subject: "owner key")
    }

    var formFields: [OwnerFormField] {
        [OwnerFormField(name: Self.fieldName, label: "Owner key", autocomplete: "current-password")]
    }

    func authenticate(_ fields: [String: String], peer: PeerAddress) -> OwnerAuthentication {
        let storedHash: String
        do {
            storedHash = try OwnerKey.storedHash(in: directory)
        } catch {
            return .unavailable("No owner key is set on this Mac. Run `mirroir-mcp auth owner-key` there.")
        }
        let throttle = throttles.throttle(for: peer)
        switch throttle.begin() {
        case .refused(_, let retryAfter):
            return .throttled(retryAfter: Int(retryAfter.rounded(.up)))
        case .admitted:
            break
        }
        guard let typed = fields[Self.fieldName], OwnerKey.matches(typed: typed, storedHash: storedHash) else {
            throttle.end(.failed)
            DebugLog.persist("oauth", "wrong owner key from \(peer.host)")
            return .refused
        }
        throttle.end(.succeeded)
        return .owner
    }
}
