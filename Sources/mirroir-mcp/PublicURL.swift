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
// ABOUTME: The public URL of serve's public mode, parsed once: its host, authority and origin, and the resources under it.
// ABOUTME: Every public path is held to its authority (Host) and the viewer's WebSocket to its origin.

import Foundation

/// `--public-url`: `https`, a DNS name, an optional port and nothing after
/// it. The issuer, the protected resources, the Host rule and the Origin
/// rule all derive from it, so they cannot disagree.
struct PublicURL: Equatable, Sendable {

    /// Why a public URL is refused.
    enum ParseError: LocalizedError, Equatable {
        case notHTTPS(String)
        case noHost(String)
        case addressLiteral(String)
        case extraParts(String)

        var errorDescription: String? {
            switch self {
            case .notHTTPS(let text):
                return "\(text) is not an https URL. Public mode serves https only."
            case .noHost(let text):
                return "\(text) has no host name."
            case .addressLiteral(let text):
                return "\(text) names an IPv6 address; give the DNS name the certificate is issued for."
            case .extraParts(let text):
                return "\(text) must be the scheme and host alone, e.g. https://phone.example.com "
                    + "(no path, query, fragment or user name)."
            }
        }
    }

    /// The host name, lower-case.
    let host: String
    /// The port, when the URL names one other than 443.
    let port: Int?

    /// `host` or `host:port`, what a request's Host header must say.
    var authority: String { port.map { "\(host):\($0)" } ?? host }
    /// `https://authority`, the issuer and the page origin.
    var origin: String { "\(ResourceIdentifier.scheme)://\(authority)" }

    /// - Throws: `ParseError`.
    init(_ text: String) throws {
        guard let components = URLComponents(string: text),
              components.scheme?.lowercased() == ResourceIdentifier.scheme else { throw ParseError.notHTTPS(text) }
        guard let host = components.host, !host.isEmpty else { throw ParseError.noHost(text) }
        guard !host.contains(":") else { throw ParseError.addressLiteral(text) }
        guard components.user == nil, components.password == nil, components.query == nil,
              components.fragment == nil, components.path.isEmpty || components.path == "/" else {
            throw ParseError.extraParts(text)
        }
        self.host = host.lowercased()
        self.port = components.port.flatMap { $0 == ResourceIdentifier.defaultPort ? nil : $0 }
    }

    /// The issuer: the origin as a URL.
    var issuer: URL? { URL(string: origin) }

    /// The resource served at `path` under this URL, e.g. `/mcp`.
    func resource(at path: String) -> ResourceIdentifier? {
        ResourceIdentifier(origin + path)
    }

    /// Whether a Host header names this URL: the authority, letter case
    /// aside, with `:443` accepted for a URL without a port.
    func accepts(hostHeader: String?) -> Bool {
        guard var given = hostHeader?.lowercased() else { return false }
        if port == nil, given.hasSuffix(":\(ResourceIdentifier.defaultPort)") {
            given.removeLast(":\(ResourceIdentifier.defaultPort)".count)
        }
        return given == authority
    }
}
