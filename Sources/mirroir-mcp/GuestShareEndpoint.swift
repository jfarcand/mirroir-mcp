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
// ABOUTME: /share and /share/code: a guest opens the link, presses Continue, and types the code the owner reads to them.
// ABOUTME: Loading a page never changes anything; only a form sent from this Mac's own page does.

import Foundation
import HelperLib

enum GuestShareEndpoint {

    /// Where a link leads. Every link shows the same first page; the form on it decides.
    static func link(_ request: HTTPRequest, peer: PeerAddress, routes: GuestRoutes) -> HTTPResponse {
        guard request.method == "POST" else { return GuestPages.start }
        guard SharingRequestCheck.isOwnForm(request, origin: routes.publicURL.origin) else { return GuestPages.notFromHere }
        if isOwner(request, routes: routes) { return GuestPages.ownerBrowser }
        guard let token = (try? URLFormCodec.decode(request.query))?[GuestPath.tokenItem], !token.isEmpty else {
            return GuestPages.linkDoesNotWork
        }
        // Let in to the share of this link, live or over: the link is not used again.
        if let share = routes.visitor(of: request).share, routes.engine.share(ofLink: token) == share {
            return seeOther(GuestPath.watch)
        }
        let browser = SharingCookies.guestAsking.value(in: request) ?? HostCookie.freshValue()
        let standing = routes.engine.ask(link: token, browser: browser, label: label(of: request), address: peer.host)
        guard standing != .none else { return GuestPages.linkDoesNotWork }
        var response = seeOther(GuestPath.code)
        response.cookies = [SharingCookies.guestAsking.header(browser, lifetime: TimingConstants.sharingLinkLifetimeSeconds)]
        return response
    }

    /// Where the browser waits and types its code.
    static func code(_ request: HTTPRequest, peer: PeerAddress, routes: GuestRoutes) -> HTTPResponse {
        guard let browser = SharingCookies.guestAsking.value(in: request) else { return elsewhere(request, routes: routes) }
        let standing = routes.engine.standing(ofWaiting: browser)
        guard request.method == "POST" else {
            guard SharingRequestCheck.isNavigation(request) else { return GuestPages.notFromHere }
            return page(for: standing, request, routes: routes)
        }
        guard SharingRequestCheck.isOwnForm(request, origin: routes.publicURL.origin) else { return GuestPages.notFromHere }
        guard case .success(let fields) = OAuthHTTP.formFields(of: request) else { return GuestPages.notFromHere }
        let typed = fields[OAuthPages.codeField] ?? ""
        // A page left open from before: nothing was typed, so nothing is counted.
        if typed.isEmpty, case .waiting = standing { return seeOther(GuestPath.code) }
        switch routes.engine.submit(browser: browser, typed: typed, label: label(of: request), address: peer.host) {
        case .letIn(let cookie):
            var response = seeOther(GuestPath.watch)
            response.cookies = [SharingCookies.guest.header(cookie, lifetime: SharingCookies.guestLifetime),
                                SharingCookies.guestAsking.expired]
            return response
        case .standing(.waiting(let mark, wrongCode: true)):
            return GuestPages.code(mark: mark, wrongCode: true)
        case .standing:
            return seeOther(GuestPath.code)
        }
    }

    private static func page(for standing: GuestStanding, _ request: HTTPRequest, routes: GuestRoutes) -> HTTPResponse {
        switch standing {
        case .waiting(let mark, _): return GuestPages.code(mark: mark, wrongCode: false)
        case .asleep: return GuestPages.start
        case .tooManyWrongCodes: return GuestPages.tooManyWrongCodes
        case .twoBrowsers: return GuestPages.twoBrowsers
        case .none: return elsewhere(request, routes: routes)
        }
    }

    /// This browser does not wait here. One that was let in, and went back, goes to the picture.
    private static func elsewhere(_ request: HTTPRequest, routes: GuestRoutes) -> HTTPResponse {
        if case .guest = routes.visitor(of: request) { return seeOther(GuestPath.watch) }
        return GuestPages.linkDoesNotWork
    }

    private static func isOwner(_ request: HTTPRequest, routes: GuestRoutes) -> Bool {
        SharingCookies.owner.value(in: request).flatMap { routes.owner.browser(presenting: $0) } != nil
    }

    private static func label(of request: HTTPRequest) -> String { BrowserLabel.describe(request.headers["user-agent"]) }

    private static func seeOther(_ path: String) -> HTTPResponse {
        HTTPResponse(status: 303, headers: OAuthHTTP.noStore.merging(["Location": path]) { _, given in given })
    }
}
