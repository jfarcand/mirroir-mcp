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
// ABOUTME: The owner's part of the public listener: the one address where a signed-in browser sees and ends sharing.
// ABOUTME: It can only cut. Nothing here lets anyone in, makes a link or lengthens a share.

import Foundation
import HelperLib

/// The Mac as its owner's pages name it.
struct OwnerMac: Equatable, Sendable {
    /// The Mac's own name.
    let name: String
    /// The relay it is enrolled with, when it is.
    var relay: Relay?

    /// Where the relay's own pages are.
    struct Relay: Equatable, Sendable {
        let url: String

        var host: String { URL(string: url)?.host() ?? url }
        var usagePage: String { url + "/usage" }
    }
}

/// The owner's page on the public listener. No other listener has it.
struct OwnerRoutes: Sendable {
    let publicURL: PublicURL
    let engine: SharingEngine
    let signIn: OwnerSignIn.BrowserSide
    let mac: OwnerMac
    /// Whether this Mac shows a picture to guests at all.
    let hasPicture: Bool
    let views = OwnerViews()
    /// Counts of browsers that are not signed in. A browser that is has none: nobody can use up its End.
    let limits = OAuthRateLimiter()

    static let paths = [OwnerPagePath.sharing]

    func owns(path: String) -> Bool { Self.paths.contains(path) }

    /// The refusal a request earns from its head, or nil to read its body. A
    /// signed-in browser is told to `report`: its connection keeps its place.
    func refusal(of request: HTTPRequest, report: HTTPAuthenticationReport) -> HTTPResponse? {
        guard ["GET", "POST"].contains(request.method) else { return OAuthHTTP.methodNotAllowed(["GET", "POST"]) }
        let length = request.headers["content-length"].flatMap(Int.init) ?? 0
        guard length <= (request.method == "POST" ? TimingConstants.oauthMaxBodyBytes : 0) else {
            return .text(413, "The body is too large.")
        }
        // Only asked here: the use is counted when the request is answered, off the listener's queue.
        if isFromAWindow(request), let cookie = SharingCookies.owner.value(in: request), signIn.knows(cookie) {
            report.authenticated()
        }
        return nil
    }

    /// The answer to a request that passed `refusal`, sent from `peer`.
    func respond(to request: HTTPRequest, peer: PeerAddress) -> HTTPResponse {
        guard isFromAWindow(request) else { return OwnerPages.notFromHere }
        if let cookie = SharingCookies.owner.value(in: request), let browser = signIn.browser(presenting: cookie) {
            return OwnerSharingEndpoint.respond(to: request, from: OwnerSession(browser: browser, cookie: cookie), routes: self)
        }
        if case .limited(let seconds) = limits.admit(.ownerPage, from: peer) {
            return OwnerPages.tooManyRequests(retryAfter: seconds)
        }
        return OwnerSignInEndpoint.respond(to: request, peer: peer, routes: self)
    }

    /// The window itself goes there, or sends a form of this page. The relay's own page links here, so a load may come
    /// from another site; it changes nothing.
    private func isFromAWindow(_ request: HTTPRequest) -> Bool {
        request.method == "GET" ? SharingRequestCheck.isNavigation(request)
            : SharingRequestCheck.isOwnForm(request, origin: publicURL.origin)
    }

    /// Load the page again, so that going back or reloading never repeats a form.
    static func seeOther(_ query: String = "", cookies: [String] = []) -> HTTPResponse {
        var response = HTTPResponse(
            status: 303, headers: OAuthHTTP.noStore.merging(["Location": OwnerPagePath.sharing + query]) { _, given in given })
        response.cookies = cookies
        return response
    }
}
