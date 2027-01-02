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
// ABOUTME: The cookies of sharing, each with a name of its own: a route gives access from its own cookie and no other.
// ABOUTME: Also the checks that a request comes from a page of this Mac, or from a window's own navigation.

import HelperLib

enum SharingCookies {

    /// A browser signed in as the owner. Lax: the sharing page is opened from a link on the relay's page.
    static let owner = HostCookie("mirroir-owner", sameSite: .lax)

    /// A browser that waits for its sign-in code. It gives no access.
    static let ownerAsking = HostCookie("mirroir-owner-asking", sameSite: .lax)

    /// A browser that waits for the code the owner was sent. It gives no access.
    static let guestAsking = HostCookie("mirroir-guest-asking", sameSite: .strict)

    /// A browser let in to a share.
    static let guest = HostCookie("mirroir-guest", sameSite: .strict)

    /// How long a browser keeps the admission cookie: the share's record alone
    /// decides what it opens, and after the end it still says "Sharing has ended".
    static let guestLifetime = TimingConstants.sharingMaxLifetimeSeconds + TimingConstants.sharingEndedKnownSeconds
}

/// Where a request to a page of sharing may come from. A browser too old to
/// say is refused: another Mac of the same relay is the same site for a
/// browser, so nothing else tells its pages from this Mac's.
enum SharingRequestCheck {

    /// The window itself goes to the page: no script reads it, no other page frames it.
    static func isNavigation(_ request: HTTPRequest) -> Bool {
        request.headers["sec-fetch-mode"] == "navigate" && request.headers["sec-fetch-dest"] == "document"
    }

    /// The person opened it: from this Mac's own page, or by typing it or from an app. A page of another Mac of
    /// the same relay is the same site to a browser, so its navigations carry this Mac's cookies.
    static func isOpenedByThePerson(_ request: HTTPRequest) -> Bool {
        comesFromOwnPage(request) || request.headers["sec-fetch-site"] == "none"
    }

    /// A form of this Mac's own page sent it.
    static func isOwnForm(_ request: HTTPRequest, origin: String) -> Bool {
        request.headers["origin"] == origin && comesFromOwnPage(request) && isNavigation(request)
    }

    /// A page of this Mac sent it, or its script.
    static func comesFromOwnPage(_ request: HTTPRequest) -> Bool {
        request.headers["sec-fetch-site"] == "same-origin"
    }

    /// A page of this Mac opens a WebSocket. `Origin` decides, and every
    /// browser sends it; not all say the rest.
    static func isOwnSocket(_ request: HTTPRequest, origin: String) -> Bool {
        request.headers["origin"] == origin && [nil, "same-origin"].contains(request.headers["sec-fetch-site"])
    }
}
