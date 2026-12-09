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
// ABOUTME: The rules a client's redirect URI must meet to be registered, and the exact match an authorization request must make.
// ABOUTME: Only https, or http on a loopback address whose port may vary (RFC 8252 §7.3); never a fragment, user info or wildcard.

import Foundation
import HelperLib

/// Where an authorization server may send a browser back to. A redirect to a
/// URI the client did not register is how a code is stolen, so registration
/// is strict and matching is exact: the only freedom is the port of a
/// loopback redirect, which a native app picks when it starts listening.
enum RedirectURIRules {

    /// The host names that mean "this machine" (RFC 8252 §7.3, §8.3).
    static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "[::1]", "::1"]

    /// Whether `uri` may be registered: an absolute `https` URI with a host,
    /// or `http` on a loopback host; no fragment, user info, wildcard,
    /// backslash, whitespace, control character or character outside ASCII,
    /// so no host is shown that only looks like another. The host must be a DNS
    /// name (letters, digits, dots, hyphens; an internationalized name in its
    /// `xn--` form) or an IP address, so its origin is always a valid CSP source,
    /// and short enough to be shown whole to the owner, who judges a request by it.
    static func isAcceptable(_ uri: String) -> Bool {
        guard !uri.unicodeScalars.contains(where: forbidden), !uri.contains("#"),
              let components = URLComponents(string: uri),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty,
              host.count <= TimingConstants.oauthApprovalMaxFieldCharacters,
              let wireHost = URL(string: uri)?.host, isSourceHost(wireHost),
              components.user == nil, components.password == nil else { return false }
        switch scheme {
        case "https": return true
        case "http": return isLoopback(host: host)
        default: return false
        }
    }

    /// Whether `requested` is the registered `registered`: the same text, or,
    /// for an `http` loopback registration, the same text but for the port.
    static func matches(requested: String, registered: String) -> Bool {
        if requested == registered { return true }
        guard isAcceptable(requested), isAcceptable(registered),
              let wanted = URLComponents(string: requested),
              let known = URLComponents(string: registered),
              wanted.scheme == "http", known.scheme == "http",
              let host = known.host, isLoopback(host: host) else { return false }
        return wanted.host == known.host
            && wanted.percentEncodedPath == known.percentEncodedPath
            && wanted.percentEncodedQuery == known.percentEncodedQuery
    }

    /// Whether `requested` matches any of `registered`.
    static func matchesAny(requested: String, registered: [String]) -> Bool {
        registered.contains { matches(requested: requested, registered: $0) }
    }

    /// Whether `uri` points at this machine.
    static func isLoopback(_ uri: String) -> Bool {
        guard let host = URLComponents(string: uri)?.host else { return false }
        return isLoopback(host: host)
    }

    /// The scheme, host and port of `uri`, as a CSP source or an `Origin` value.
    /// An internationalized host is given in its `xn--` form, as browsers
    /// compare it.
    static func origin(of uri: String) -> String? {
        guard let components = URLComponents(string: uri),
              let scheme = components.scheme?.lowercased(),
              let host = URL(string: uri)?.host?.lowercased() else { return nil }
        let bracketed = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        guard let port = components.port else { return "\(scheme)://\(bracketed)" }
        return "\(scheme)://\(bracketed):\(port)"
    }

    /// The host of `uri`, lower-cased, as the consent page shows it.
    static func host(of uri: String) -> String? {
        URLComponents(string: uri)?.host?.lowercased()
    }

    private static func isLoopback(host: String) -> Bool {
        loopbackHosts.contains(host.lowercased())
    }

    /// Whether `host`, as `URL` gives it (an IPv6 address unbracketed), can
    /// stand in a CSP host source: a DNS name of letters, digits, dots and
    /// hyphens, or an IPv6 address of hex digits, colons and dots.
    private static func isSourceHost(_ host: String) -> Bool {
        let bare = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        guard !bare.isEmpty else { return false }
        if bare.contains(":") {
            return bare.unicodeScalars.allSatisfy { $0.properties.isASCIIHexDigit || $0 == ":" || $0 == "." }
        }
        return bare.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "." || $0 == "-"
        }
    }

    /// A character no redirect URI may hold.
    private static func forbidden(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x21 || scalar.value >= 0x7F || scalar == "\\" || scalar == "*"
            || CharacterSet.whitespacesAndNewlines.contains(scalar)
    }
}
