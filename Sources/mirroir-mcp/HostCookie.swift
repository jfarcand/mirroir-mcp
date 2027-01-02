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
// ABOUTME: A cookie only this host can set and read: its name, its SameSite rule, and how its value is made, read and written.
// ABOUTME: Pure header text. What a value allows is decided by whoever reads it, never here.

import Foundation
import HelperLib

/// One `__Host-` cookie. The prefix makes a browser keep it for this exact
/// host, over TLS, with no `Domain`: no other site and no sibling host can
/// plant one. `HttpOnly` keeps it from scripts.
struct HostCookie: Equatable, Sendable {

    /// When a browser sends the cookie on a request another site started.
    enum SameSite: String, Sendable {
        /// On the window's own navigations, never on a form another site posts.
        case lax = "Lax"
        /// Never.
        case strict = "Strict"
    }

    /// The prefix a browser enforces the host rule for.
    static let prefix = "__Host-"

    /// The characters of base64url without padding.
    private static let valueCharacters = Set(
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")

    /// The whole name, `prefix` included.
    let name: String
    let sameSite: SameSite

    /// - Parameter suffix: The name after `__Host-`.
    init(_ suffix: String, sameSite: SameSite) {
        name = Self.prefix + suffix
        self.sameSite = sameSite
    }

    /// The length of every value this Mac sets.
    static var valueLength: Int {
        OAuthSecret.base64URL([UInt8](repeating: 0, count: TimingConstants.oauthApprovalBrowserBytes)).count
    }

    /// A value no one can predict, for a browser that has none.
    static func freshValue(randomBytes: (Int) -> [UInt8] = { OAuthSecret.randomBytes($0) }) -> String {
        OAuthSecret.base64URL(randomBytes(TimingConstants.oauthApprovalBrowserBytes))
    }

    /// Whether `value` has the form of the values this Mac sets.
    static func isWellFormed(_ value: String) -> Bool {
        value.count == valueLength && value.allSatisfy(valueCharacters.contains)
    }

    /// The value `request` carries: nil when it has no such cookie, when it
    /// has it twice, or when the value is not in the form this Mac sets.
    func value(in request: HTTPRequest) -> String? {
        guard let header = request.headers["cookie"] else { return nil }
        // By bytes, as a browser compares them. A sibling host can set a cookie whose name starts with a
        // Unicode space, or whose value holds a character Swift takes for ";": neither may read as this one.
        let start = Array((name + "=").utf8)
        let values = header.utf8.split(separator: UInt8(ascii: ";")).compactMap { pair -> String? in
            let trimmed = pair.drop { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") }
            guard trimmed.starts(with: start) else { return nil }
            return String(decoding: trimmed.dropFirst(start.count), as: UTF8.self).trimmingCharacters(in: .httpBlanks)
        }
        guard values.count == 1, Self.isWellFormed(values[0]) else { return nil }
        return values[0]
    }

    /// The `Set-Cookie` value that gives a browser `value` for `lifetime` seconds.
    func header(_ value: String, lifetime: Int) -> String {
        "\(name)=\(value); Path=/; Max-Age=\(lifetime); Secure; HttpOnly; SameSite=\(sameSite.rawValue)"
    }

    /// The `Set-Cookie` value that makes a browser forget the cookie.
    var expired: String { header("", lifetime: 0) }
}
