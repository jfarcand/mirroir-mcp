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
/// `SameSite=Lax` sends it on the window's own navigations and on a form its
/// own page posts, never on a form another site posts. `HostCookie` holds the
/// rules every cookie of this Mac follows.
enum ApprovalCookie {

    /// Sent on the window's own navigations and on a form its own page posts.
    private static let cookie = HostCookie("mirroir-approval", sameSite: .lax)

    static var name: String { cookie.name }

    /// The value `request` carries, when it is one this Mac could have set.
    static func value(in request: HTTPRequest) -> String? {
        cookie.value(in: request)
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
        cookie.header(value, lifetime: lifetime)
    }
}
