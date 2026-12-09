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
// ABOUTME: Client ID Metadata Documents: the rules a URL client_id must meet before anything is fetched, and the
// ABOUTME: checks the fetched JSON must pass to become a public client row. No network access here.

import Foundation
import HelperLib

/// A client whose `client_id` is an `https` URL needs no registration: the
/// URL serves a JSON document describing it (draft-ietf-oauth-client-id-
/// metadata-document). The URL comes from whoever sends the authorization
/// request, so it is held to strict rules before it is fetched, and the
/// document to strict rules before it is trusted. A document becomes a
/// public client: it names no secret anyone could keep.
enum CIMDDocument {

    /// Why a URL or document is refused. The reason never quotes the document.
    struct Refusal: Error, Equatable, Sendable, CustomStringConvertible {
        let reason: String
        var description: String { reason }

        init(_ reason: String) {
            self.reason = reason
        }
    }

    /// Whether `clientID` has the shape of a metadata document URL. It says
    /// nothing about whether the URL may be fetched.
    static func isMetadataDocumentID(_ clientID: String) -> Bool {
        clientID.hasPrefix("https://")
    }

    /// The rules on a document URL that need no network: `https` on the
    /// default port, a host, a path that is not `/` and holds no dot segment,
    /// no credentials or fragment, written exactly as it parses. Every
    /// character is printable ASCII, tested before any parser reads the text,
    /// and the host is short enough to be shown whole: the owner judges a
    /// request by the host of this URL.
    static func checkURL(_ text: String) -> Result<URL, Refusal> {
        guard text.utf8.count <= TimingConstants.oauthMaxClientIDURLLength else { return .failure(Refusal("too long")) }
        guard !text.unicodeScalars.contains(where: {
            $0.value <= 0x20 || $0.value >= 0x7F || CharacterSet.whitespacesAndNewlines.contains($0)
        }) else { return .failure(Refusal("whitespace, a control character or a character outside ASCII")) }
        guard let components = URLComponents(string: text), let url = components.url else {
            return .failure(Refusal("not a URL"))
        }
        guard components.scheme == ResourceIdentifier.scheme else { return .failure(Refusal("not https")) }
        guard let host = components.host, !host.isEmpty, host == host.lowercased() else {
            return .failure(Refusal("no lower-case host"))
        }
        guard host.count <= TimingConstants.oauthApprovalMaxFieldCharacters else {
            return .failure(Refusal("a host too long to be shown whole"))
        }
        guard components.user == nil, components.password == nil else {
            return .failure(Refusal("credentials in the URL"))
        }
        guard components.port == nil else { return .failure(Refusal("a port")) }
        guard components.fragment == nil else { return .failure(Refusal("a fragment")) }
        let path = components.percentEncodedPath
        guard path.count >= 2 else { return .failure(Refusal("no path")) }
        guard !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            return .failure(Refusal("a dot segment"))
        }
        guard url.absoluteString == text else { return .failure(Refusal("not in canonical form")) }
        return .success(url)
    }

    /// The public client `body`, fetched from `url`, describes.
    ///
    /// - Parameters:
    ///   - now: When it was fetched.
    ///   - maxAge: How long the document said it may be cached, if it said;
    ///     it is fetched again after that or after a day, whichever is sooner.
    ///   - inactivity: How long the client lives without being used.
    static func client(from body: Data, url: String, now: Date, maxAge: TimeInterval?,
                       inactivity: TimeInterval) -> Result<OAuthClient, Refusal> {
        guard let document = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return .failure(Refusal("the document is not a JSON object"))
        }
        guard document["client_id"] as? String == url else {
            return .failure(Refusal("the document's client_id is not its URL"))
        }
        if let method = document["token_endpoint_auth_method"] {
            guard method as? String == TokenEndpointAuthMethod.none.rawValue else {
                return .failure(Refusal("token_endpoint_auth_method must be none"))
            }
        }
        guard let uris = document["redirect_uris"] as? [String], !uris.isEmpty,
              uris.count <= TimingConstants.oauthMaxRedirectURIs,
              uris.allSatisfy(RedirectURIRules.isAcceptable) else {
            return .failure(Refusal("redirect_uris must list 1 to \(TimingConstants.oauthMaxRedirectURIs) "
                + "https or loopback URIs"))
        }
        // The document lists what the client can do; only the code flow is
        // offered to it, and a client that cannot run that is refused.
        if let grants = document["grant_types"] {
            guard let names = grants as? [String], names.contains(OAuthGrantType.authorizationCode.rawValue) else {
                return .failure(Refusal("grant_types does not include authorization_code"))
            }
        }
        if let responses = document["response_types"] {
            guard let names = responses as? [String], names.allSatisfy({ $0 == "code" }) else {
                return .failure(Refusal("response_types may only be code"))
            }
        }
        var texts: [String: String] = [:]
        for field in ["client_name", "client_uri"] {
            guard let value = document[field] else { continue }
            guard let text = value as? String,
                  !text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
                return .failure(Refusal("\(field) must be text without control characters"))
            }
            texts[field] = text
        }
        let name = texts["client_name"].map { String($0.prefix(TimingConstants.oauthMaxClientNameLength)) }
            ?? URLComponents(string: url)?.host ?? url
        let freshFor = min(maxAge ?? .infinity, TimeInterval(TimingConstants.oauthMetadataDocumentLifetimeSeconds))
        return .success(OAuthClient(
            clientID: url, name: name, registration: .metadataDocument, authMethod: .none, secretHash: nil,
            grantTypes: [.authorizationCode, .refreshToken], redirectURIs: uris, createdAt: now,
            clientURI: texts["client_uri"], expiresAt: now + inactivity, authorizedAt: now,
            refreshAt: now + max(0, freshFor)))
    }

    /// The `max-age` of a `Cache-Control` value, in seconds, if it names one.
    static func maxAge(cacheControl: String?) -> TimeInterval? {
        guard let cacheControl else { return nil }
        for directive in cacheControl.split(separator: ",") {
            let parts = directive.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0].lowercased() == "max-age", let seconds = Int(parts[1]), seconds >= 0 {
                return TimeInterval(seconds)
            }
        }
        return nil
    }
}
