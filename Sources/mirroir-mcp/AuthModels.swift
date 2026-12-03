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
// ABOUTME: The value types the authorization seams exchange: a canonical resource identifier, a grant summary,
// ABOUTME: a token verdict and a peer address. Pure values, no state and no I/O.

import Foundation

/// A protected resource's identifier (RFC 8707, RFC 9728), in the one form
/// every comparison uses: `https`, lower-case host, no default port, no
/// trailing slash, no query, fragment or user info. A token is bound to one
/// identifier and admitted only where that same identifier is served.
struct ResourceIdentifier: Hashable, Sendable, CustomStringConvertible {

    /// The only scheme a resource may use.
    static let scheme = "https"
    /// The port `https` implies, dropped from the canonical form.
    static let defaultPort = 443

    /// The canonical text, e.g. `https://phone.example.com/mcp`.
    let canonical: String

    /// Canonicalize `text`, or nil when it is not an `https` URL with a host
    /// and only a path after it.
    init?(_ text: String) {
        guard let components = URLComponents(string: text),
              components.scheme?.lowercased() == Self.scheme,
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { return nil }
        var authority = host.lowercased()
        if let port = components.port, port != Self.defaultPort {
            authority += ":\(port)"
        }
        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        canonical = "\(Self.scheme)://\(authority)\(path)"
    }

    /// The identifier as a URL.
    var url: URL? { URL(string: canonical) }

    var description: String { canonical }
}

/// What a valid access token was granted: enough to log who acted and to
/// close live sessions when the grant is withdrawn. Never holds a token value.
struct AccessGrantSummary: Equatable, Sendable {
    /// The grant the token belongs to; revocation works per grant.
    let grantID: String
    /// The client the grant was made to.
    let clientID: String
    /// The scopes granted.
    let scope: Set<String>
    /// The one resource the token is valid for.
    let resource: ResourceIdentifier
    /// When the access token stops being valid.
    let expiresAt: Date
}

/// The answer to "is this bearer token good for this resource?".
enum TokenVerdict: Equatable, Sendable {
    case valid(AccessGrantSummary)
    /// Unknown, expired, revoked, or issued for another resource.
    case invalid
}

/// The address a request came from, as the listener saw it. Rate limits and
/// logs key on it; it is never used to decide who the owner is.
struct PeerAddress: Hashable, Sendable {
    /// The IP address in text form, without a port.
    let host: String
}
