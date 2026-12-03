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
// ABOUTME: Client authentication at the token and revocation endpoints: none, client_secret_basic or client_secret_post.
// ABOUTME: Credentials sent two ways, a public client presenting a secret, or a wrong secret are refused as RFC 6749 §2.3 says.

import Foundation

/// Reads who a token request says it is from, and checks it against the
/// registered client. One method per request: a `Basic` header and a
/// `client_secret` in the body together are refused, so no two readers can
/// disagree on which secret counted.
enum OAuthClientAuthentication {

    /// What a request presented.
    struct Presented: Equatable, Sendable {
        let clientID: String
        let secret: String?
        /// Whether the credentials came in an `Authorization: Basic` header,
        /// which makes an `invalid_client` a 401.
        let usedBasic: Bool
    }

    /// The credentials in `headers` and `fields`.
    static func presented(headers: [String: String], fields: [String: String]) -> Result<Presented, OAuthError> {
        let formID = fields["client_id"]
        let formSecret = fields["client_secret"]
        if let header = headers["authorization"], isBasic(header) {
            guard let (id, secret) = basicCredentials(header) else {
                return .failure(OAuthError(.invalidRequest, "Malformed Basic authorization header."))
            }
            guard formSecret == nil else {
                return .failure(OAuthError(.invalidRequest, "Client credentials must be sent by one method only."))
            }
            if let formID, formID != id {
                return .failure(OAuthError(.invalidClient, "The client_id does not match the Basic credentials."))
            }
            return .success(Presented(clientID: id, secret: secret, usedBasic: true))
        }
        guard let formID, !formID.isEmpty else {
            return .failure(OAuthError(.invalidRequest, "Missing client_id."))
        }
        return .success(Presented(clientID: formID, secret: formSecret, usedBasic: false))
    }

    /// The registered client `presented` proves to be. A confidential client
    /// must present its secret; a public one must present none.
    static func authenticate(_ presented: Presented, clients: OAuthClientStore) -> Result<OAuthClient, OAuthError> {
        guard let client = clients.client(id: presented.clientID) else {
            return .failure(OAuthError(.invalidClient, "Unknown client."))
        }
        if client.isConfidential {
            guard let secret = presented.secret, let stored = client.secretHash,
                  OAuthSecret.matches(presented: secret, storedHash: stored) else {
                return .failure(OAuthError(.invalidClient, "Client authentication failed."))
            }
        } else if presented.secret != nil {
            return .failure(OAuthError(.invalidClient, "A public client presents no secret."))
        }
        return .success(client)
    }

    /// Whether `header` uses the `Basic` scheme, in any letter case.
    static func isBasic(_ header: String) -> Bool {
        header.split(separator: " ", maxSplits: 1).first?.lowercased() == "basic"
    }

    /// The id and secret of a `Basic` header: base64 of `id:secret`, each
    /// percent-encoded (RFC 6749 §2.3.1). A `+` stays a plus: many clients
    /// send secrets unencoded. Nil when malformed or the id is empty.
    static func basicCredentials(_ header: String) -> (String, String)? {
        let parts = header.split(separator: " ", maxSplits: 1)
        guard parts.count == 2,
              let decoded = Data(base64Encoded: parts[1].trimmingCharacters(in: .whitespaces)),
              let text = String(data: decoded, encoding: .utf8),
              let colon = text.firstIndex(of: ":") else { return nil }
        guard let id = text[..<colon].removingPercentEncoding, !id.isEmpty,
              let secret = text[text.index(after: colon)...].removingPercentEncoding else { return nil }
        return (id, secret)
    }
}
