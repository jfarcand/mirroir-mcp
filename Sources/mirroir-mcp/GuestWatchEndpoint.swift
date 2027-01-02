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
// ABOUTME: /watch, its state and its socket: who may watch now, what the page is told, and the switch to the picture.
// ABOUTME: The admission cookie alone opens the socket, so a request from any page but this Mac's own stops before it is read.

import Foundation
import HelperLib

enum GuestWatchEndpoint {

    /// What a browser gets at `/watch`.
    enum Answer: String {
        case live
        /// This Mac shows no picture.
        case off
        /// Other guests hold every place.
        case full
        case ended
        case unknown
    }

    /// Names the page a request comes from, so that one coming back does not push out a newer one.
    static let pageItem = "page"
    /// Why the page with the picture sent its window here: one of the two values below.
    static let stoppedItem = "stopped"
    static let stoppedElsewhere = "elsewhere"
    static let stoppedOff = "off"

    private static func answer(to request: HTTPRequest, routes: GuestRoutes)
        -> (answer: Answer, guest: GuestIdentity?, endsAt: Date?) {
        switch routes.visitor(of: request) {
        case .unknown: return (.unknown, nil, nil)
        case .ended: return (.ended, nil, nil)
        case .guest(let guest, _, let endsAt):
            guard let hub = routes.hub else { return (.off, guest, endsAt) }
            return (hub.hasPlace(for: guest) ? .live : .full, guest, endsAt)
        }
    }

    // MARK: - The page

    static func page(_ request: HTTPRequest, routes: GuestRoutes) -> HTTPResponse {
        guard SharingRequestCheck.isNavigation(request) else { return GuestPages.notFromHere }
        switch answer(to: request, routes: routes).answer {
        case .unknown: return GuestPages.notThisBrowser
        case .ended:
            // The page with the picture comes here by itself once it is cut; that is no try.
            if case .ended(let share) = routes.visitor(of: request), !SharingRequestCheck.comesFromOwnPage(request) {
                routes.engine.log.countRefused(share)
            }
            return GuestPages.ended
        case .off: return GuestPages.liveViewOff
        case .full: return GuestPages.noPlace
        case .live:
            switch item(stoppedItem, of: request) {
            case stoppedElsewhere?: return GuestPages.tookOver
            case stoppedOff?: return GuestPages.liveViewOff
            // The page with the picture takes the place of the one that watches, so another site may not open it.
            case nil where !SharingRequestCheck.isOpenedByThePerson(request): return GuestPages.openedElsewhere
            default: return GuestPages.watching(authority: routes.publicURL.authority)
            }
        }
    }

    // MARK: - The state

    /// What the page asks before it connects, and after its connection closed: the picture stops before anything can say why.
    static func state(_ request: HTTPRequest, routes: GuestRoutes) -> HTTPResponse {
        guard SharingRequestCheck.comesFromOwnPage(request) else { return .text(403, "Asked by this Mac's own page only.") }
        let (answer, guest, endsAt) = answer(to: request, routes: routes)
        var reply: [String: Any] = ["state": answer.rawValue]
        if let guest, let endsAt {
            if case .limited(let seconds) = routes.limits.admit(.guestState, party: guest.share.description) {
                return OAuthHTTP.rateLimited(retryAfter: seconds)
            }
            reply["secondsLeft"] = max(0, Int(endsAt.timeIntervalSince(routes.engine.now())))
            let page = pageName(of: request)
            reply["elsewhere"] = routes.hub?.guestPage(of: guest.share).map { $0 != page } ?? false
        }
        return OAuthHTTP.json(200, reply, headers: OAuthHTTP.noStore)
    }

    // MARK: - The socket

    /// The WebSocket of the picture, or its refusal. A page that is not this
    /// Mac's own is refused first: it takes no one's place and uses none of the share's count.
    static func upgrade(_ request: HTTPRequest, routes: GuestRoutes, report: HTTPAuthenticationReport) -> HTTPUpgrade {
        guard SharingRequestCheck.isOwnSocket(request, origin: routes.publicURL.origin) else {
            return .refused(.text(403, "A WebSocket is accepted from \(routes.publicURL.origin) only."))
        }
        let acceptKey: String
        switch ViewerUpgradeCheck.handshake(request) {
        case .refused(let response): return .refused(response)
        case .accepted(let key): acceptKey = key
        }
        guard case .guest(let guest, _, _) = routes.visitor(of: request) else {
            return .refused(.text(403, "This browser cannot watch now."))
        }
        if case .limited(let seconds) = routes.limits.admit(.guestSocket, party: guest.share.description) {
            return .refused(OAuthHTTP.rateLimited(retryAfter: seconds))
        }
        guard let hub = routes.hub else { return .refused(.text(503, "The live view is off.")) }
        report.authenticated()
        let page = pageName(of: request)
        return .accepted { connection, leftover, queue in
            let address = routes.client(of: connection.endpoint).host
            ViewerHTTPRoutes.openSession(
                on: connection, acceptKey: acceptKey, leftover: leftover, queue: queue, hub: hub,
                principal: .guest(routes.engine.watcher(for: guest, from: address, page: page)), kind: "guest",
                // Asked now: once the connection is closed, its port may be another stream's.
                abort: routes.relayed?.abort(for: connection.endpoint))
        }
    }

    private static func item(_ name: String, of request: HTTPRequest) -> String? {
        (try? URLFormCodec.decode(request.query))?[name]
    }

    /// The name the page gave itself, when it has the form of the names the page's script makes.
    private static func pageName(of request: HTTPRequest) -> String? {
        item(pageItem, of: request).flatMap { HostCookie.isWellFormed($0) ? $0 : nil }
    }
}
