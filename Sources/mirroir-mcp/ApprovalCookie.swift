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
// ABOUTME: The cookie that ties a stored authorization request to the browser that opened it. Pure: it reads and writes header text.
// ABOUTME: Its value approves nothing. It says which browser may see a request's page, send its code and collect its answer.

import Foundation
import HelperLib

/// The cookie the authorize endpoint sets when it stores a request. The
/// request's page is shown, its code heard, and its answer handed out, only
/// to a browser that sends the cookie back: the address of the page is not enough.
///
/// The `__Host-` prefix makes a browser keep it for this exact host, over
/// TLS, with no `Domain`: no other site and no sibling host can plant one.
/// `SameSite=Lax` sends it on the window's own navigations and on a form its
/// own page posts, never on a form another site posts; `HttpOnly` keeps it from scripts.
enum ApprovalCookie {

    static let name = "__Host-mirroir-approval"

    /// The characters of base64url without padding.
    private static let valueCharacters = Set(
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")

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
    static func value(in request: HTTPRequest) -> String? {
        guard let header = request.headers["cookie"] else { return nil }
        let prefix = name + "="
        let values = header.split(separator: ";").compactMap { pair -> String? in
            let trimmed = pair.trimmingCharacters(in: .whitespaces)
            return trimmed.hasPrefix(prefix) ? String(trimmed.dropFirst(prefix.count)) : nil
        }
        guard values.count == 1, isWellFormed(values[0]) else { return nil }
        return values[0]
    }

    /// How long a browser keeps the cookie, in seconds: as long as a request
    /// can wait, and then as long as its answer, approved or dropped, waits to
    /// be collected.
    static var lifetime: Int {
        TimingConstants.oauthApprovalLifetimeSeconds
            + max(TimingConstants.oauthApprovalCollectApprovedSeconds, TimingConstants.oauthApprovalCollectDroppedSeconds)
    }

    /// The `Set-Cookie` header that gives a browser `value`.
    static func header(_ value: String) -> String {
        "\(name)=\(value); Path=/; Max-Age=\(lifetime); Secure; HttpOnly; SameSite=Lax"
    }
}
