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
// ABOUTME: One app with access to this iPhone, as the menu, the Permissions page and `auth list` show it.
// ABOUTME: Joins the grants, the clients that hold them and the owner's rules; pure, so tests pass their own.

import Foundation
import HelperLib

/// An app the owner allowed.
struct ConnectedApp: Equatable, Sendable, Identifiable {
    /// Its grant's id.
    let id: String
    /// What the app calls itself, which nothing checks.
    let selfName: String
    /// The site it signs in from; empty for the live viewer.
    let host: String
    /// Whether it is this Mac's own viewer page, which has no name or site of its own to doubt.
    let isViewer: Bool
    var access: AppAccess

    /// The name the owner reads: their own, or the one the app gave itself.
    var name: String { access.name ?? selfName }

    /// The apps that hold `grants`, oldest first. A grant whose client is unknown is left out:
    /// it can get no new token.
    static func list(grants: [OAuthGrant], clients: [OAuthClient], access: (String) -> AppAccess?) -> [ConnectedApp] {
        let byID = Dictionary(clients.map { ($0.clientID, $0) }, uniquingKeysWith: { first, _ in first })
        return grants.sorted { ($0.createdAt, $0.grantID) < ($1.createdAt, $1.grantID) }.compactMap { grant in
            let access = access(grant.grantID) ?? AppAccess(rules: .lookOnly)
            if grant.clientID == OAuthClient.viewerClientID {
                return ConnectedApp(id: grant.grantID, selfName: MenuBarText.viewer, host: "", isViewer: true, access: access)
            }
            guard let client = byID[grant.clientID] else { return nil }
            return ConnectedApp(
                id: grant.grantID,
                selfName: TerminalText.clean(client.name, max: TimingConstants.oauthApprovalMaxFieldCharacters),
                host: client.redirectURIs.lazy.compactMap { URL(string: $0)?.host }.first ?? "",
                isViewer: false, access: access)
        }
    }
}
