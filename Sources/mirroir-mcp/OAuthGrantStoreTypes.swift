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
// ABOUTME: The values around the grant store: lifetimes, what a revocation found, the persisted form of its file, grant ids.
// ABOUTME: Also the limit another part of serve can put on a store's grants, which is how a guest's end with their share.

import Foundation
import HelperLib

/// Limits how long the grants of a store are good, whatever the store itself
/// remembers. Asked at every exchange, refresh and check, under the store's
/// lock: an implementation reads memory only and never calls a store.
protocol GrantBounding: Sendable {
    /// When the grant `grantID` ends at the latest, or nil when it is not good now.
    func end(ofGrant grantID: String) -> Date?
    /// Whether two grants belong to the same party, whose older ones may be dropped.
    func sameParty(_ one: String, _ other: String) -> Bool
}

extension OAuthGrantStore {

    /// How long each issued thing lives.
    struct Lifetimes: Sendable {
        let code: TimeInterval
        let accessToken: TimeInterval
        let refreshToken: TimeInterval
        let family: TimeInterval

        static let standard = Lifetimes(
            code: TimeInterval(TimingConstants.oauthCodeLifetimeSeconds),
            accessToken: TimeInterval(TimingConstants.oauthAccessTokenLifetimeSeconds),
            refreshToken: TimeInterval(TimingConstants.oauthRefreshTokenLifetimeSeconds),
            family: TimeInterval(TimingConstants.oauthGrantFamilyLifetimeSeconds))
    }

    /// What `/oauth/revoke` found.
    enum Revocation: Equatable, Sendable {
        case revoked
        /// The token is not one this store issued (or no longer valid): RFC 7009 answers 200.
        case unknown
        /// The token belongs to another client.
        case otherClient
    }

    /// The prefix of the grant id every `client_credentials` token of one client shares.
    static let clientGrantPrefix = "client:"

    /// The persisted form of `grants.json`.
    struct GrantsFile: Codable {
        var grants: [OAuthGrant]
    }

    /// An id for the grant a code will make.
    static func newGrantID() -> String { "grant-" + UUID().uuidString.lowercased() }

    /// The ids of the grants stored in `directory`.
    ///
    /// - Throws: a state-file error.
    static func storedGrantIDs(in directory: String) throws -> [String] {
        try OAuthStateFile.read(GrantsFile.self, from: directory + "/" + OAuthStateFile.grantsFileName)
            .map { Array(Set($0.grants.map(\.grantID))) } ?? []
    }
}
