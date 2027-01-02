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
// ABOUTME: The one check every protected serve route makes: is the presented bearer credential good here?
// ABOUTME: Each listener fixes the credential it accepts: the static serve token, a viewer token or an OAuth access token.

import Foundation
import HelperLib

/// The credential policy of one listener, and its verdict on what a request
/// presents. The MCP endpoint reads the credential from `Authorization:
/// Bearer`, the viewer's WebSocket from its `mirroir.token.` subprotocol
/// entry; both ask the same gate.
struct AccessGate: Sendable {

    /// What a listener accepts. They never mix: a credential opens the
    /// listeners of its own kind and no other.
    enum Credential: Sendable {
        /// The static serve token, compared in constant time. The loopback MCP listener.
        case serveToken(String)
        /// A token `ViewerAccess` gave a browser. The loopback viewer.
        case viewer(ViewerAccess)
        /// An access token `verifier` issued for `resource`. A refusal points
        /// the client at `metadataURL`, the protected-resource metadata, and
        /// names `scope`.
        case oauth(verifier: any AccessTokenVerifying, resource: ResourceIdentifier,
                   metadataURL: URL, scope: String)
    }

    let credential: Credential

    /// What the app of `grantID`, admitted here, may do now.
    func rules(for grantID: String) -> CallerRules {
        guard case .oauth(let verifier, _, _, _) = credential else { return .lookOnly }
        return verifier.rules(for: grantID)
    }

    /// Judge `bearer`, the credential a request presented, or nil when it
    /// presented none.
    func admit(bearer: String?) -> AccessVerdict {
        switch credential {
        case .serveToken(let expected):
            guard let bearer, ServeToken.matches(presented: bearer, expected: expected) else {
                return .refused(challenge: AuthChallenge.bare)
            }
            return .admitted(nil)
        case .viewer(let access):
            return access.admits(bearer) ? .admitted(nil) : .refused(challenge: AuthChallenge.bare)
        case .oauth(let verifier, let resource, let metadataURL, let scope):
            guard let bearer else {
                return .refused(challenge: AuthChallenge.oauth(metadataURL: metadataURL, scope: scope,
                                                               invalidToken: false))
            }
            switch verifier.verify(bearer: bearer, for: resource) {
            case .valid(let grant):
                return .admitted(grant)
            case .invalid:
                return .refused(challenge: AuthChallenge.oauth(metadataURL: metadataURL, scope: scope,
                                                               invalidToken: true))
            }
        }
    }
}

/// A gate's verdict.
enum AccessVerdict: Equatable, Sendable {
    /// Let the request through; an OAuth credential names its grant.
    case admitted(AccessGrantSummary?)
    /// Refuse with 401. `challenge` is the `WWW-Authenticate` value; each
    /// route writes its own body around it.
    case refused(challenge: String)
}

/// The `WWW-Authenticate` values a 401 carries (RFC 6750 §3, RFC 9728 §5.1).
enum AuthChallenge {

    /// The bare scheme the static-token listeners send.
    static let bare = "Bearer"

    /// The challenge of an OAuth-protected resource: where its metadata lives
    /// and which scope to ask for, plus `error="invalid_token"` when a token
    /// was presented and refused.
    static func oauth(metadataURL: URL, scope: String, invalidToken: Bool) -> String {
        var challenge = "Bearer resource_metadata=\"\(metadataURL.absoluteString)\", scope=\"\(scope)\""
        if invalidToken { challenge += ", error=\"invalid_token\"" }
        return challenge
    }
}
