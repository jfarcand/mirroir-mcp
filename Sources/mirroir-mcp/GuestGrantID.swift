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
// ABOUTME: The id of a guest's grant, which names the share and the browser it was issued to.
// ABOUTME: An id that does not read back exactly is refused: a guest is never taken for the owner.

import Foundation
import HelperLib

/// Who a guest's tokens belong to: one share, and the one browser let in to it.
struct GuestIdentity: Hashable, Sendable {
    let share: ShareID
    let admission: UUID
}

/// Writes and reads `guest:<share>:<admission>:<unique>`.
enum GuestGrantID {

    static let prefix = "guest"
    private static let separator: Character = ":"

    /// An id for a new grant of `guest`.
    static func make(for guest: GuestIdentity) -> String {
        [prefix, guest.share.description, guest.admission.uuidString.lowercased(), UUID().uuidString.lowercased()]
            .joined(separator: String(separator))
    }

    /// The guest `grantID` names, or nil when it is not an id `make` writes.
    static func guest(of grantID: String) -> GuestIdentity? {
        let parts = grantID.split(separator: separator, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, parts[0] == prefix, let share = ShareID(parts[1]),
              let admission = ShareID(parts[2]), ShareID(parts[3]) != nil else { return nil }
        return GuestIdentity(share: share, admission: admission.value)
    }
}

/// A guest's grants are good while their share is live and their browser is
/// the one let in to it. The end is the share's as it is now, so more time
/// reaches a browser already signed in.
extension ShareRegistry: GrantBounding {

    func end(ofGrant grantID: String) -> Date? {
        GuestGrantID.guest(of: grantID).flatMap { end(for: $0) }
    }

    func sameParty(_ one: String, _ other: String) -> Bool {
        guard let guest = GuestGrantID.guest(of: one) else { return false }
        return guest == GuestGrantID.guest(of: other)
    }
}

extension OAuthGrantStore {

    /// The guests' sign-ins in `directory`, limited by their shares. The only
    /// way to open that file: without the limit its grants would outlive them.
    static func guests(of shares: ShareRegistry, in directory: String,
                       reloadInterval: TimeInterval = TimeInterval(TimingConstants.oauthStateReloadIntervalSeconds),
                       now: @escaping @Sendable () -> Date = { Date() }) throws -> OAuthGrantStore {
        try OAuthGrantStore(directory: directory, fileName: SharingStateFile.guestGrantsFileName, bound: shares,
                            reloadInterval: reloadInterval, now: now)
    }
}
