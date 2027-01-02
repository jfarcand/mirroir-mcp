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
// ABOUTME: Everything the public listener answers to guests: the link, the code, the page with the picture and its socket.
// ABOUTME: None of it reaches the approval desk or an application's token, and its counts are its own.

import Foundation
import HelperLib
import Network

/// The guests' part of the public listener. No other listener has it.
struct GuestRoutes: Sendable {
    let publicURL: PublicURL
    let engine: SharingEngine
    /// Asked only to turn the owner's own browser away from a guest's link.
    let owner: OwnerSignIn.BrowserSide
    /// Where a guest watches; nil when this Mac shows no picture.
    let hub: ViewerHub?
    /// The relay's connections, when serve holds a tunnel.
    let relayed: RelayedPeers?
    /// Counts of the guests' requests. The owner's applications have others, which a guest cannot use up.
    let limits = OAuthRateLimiter()

    /// Every path answered with anything but 404.
    static let paths = [GuestPath.share, GuestPath.code, GuestPath.watch, GuestPath.socket, GuestPath.state]
        + GuestAssets.files.keys

    func owns(path: String) -> Bool { Self.paths.contains(path) }

    /// The refusal a request earns from its head, or nil to read its body. A
    /// request of a browser that may watch is told to `report`: a relay then keeps its connection.
    func refusal(of request: HTTPRequest, report: HTTPAuthenticationReport) -> HTTPResponse? {
        let takesForm = [GuestPath.share, GuestPath.code].contains(request.path)
        let allowed = takesForm ? ["GET", "POST"] : ["GET"]
        guard allowed.contains(request.method) else { return OAuthHTTP.methodNotAllowed(allowed) }
        let length = request.headers["content-length"].flatMap(Int.init) ?? 0
        guard length <= (request.method == "POST" ? TimingConstants.oauthMaxBodyBytes : 0) else {
            return .text(413, "The body is too large.")
        }
        if request.path == GuestPath.socket { return .text(400, "Expected a WebSocket upgrade.") }
        if isForGuest(request), case .guest = visitor(of: request) { report.authenticated() }
        return nil
    }

    /// The answer to a request that passed `refusal`, sent from `peer`.
    func respond(to request: HTTPRequest, peer: PeerAddress) -> HTTPResponse {
        if let asset = GuestAssets.files[request.path] { return ViewerHTTPRoutes.response(for: asset) }
        if request.path == GuestPath.state { return GuestWatchEndpoint.state(request, routes: self) }
        if case .limited(let seconds) = limits.admit(.guestPage, from: peer) {
            return GuestPages.tooManyRequests(retryAfter: seconds)
        }
        switch request.path {
        case GuestPath.share: return GuestShareEndpoint.link(request, peer: peer, routes: self)
        case GuestPath.code: return GuestShareEndpoint.code(request, peer: peer, routes: self)
        default: return GuestWatchEndpoint.page(request, routes: self)
        }
    }

    /// Who the admission cookie of `request` names.
    func visitor(of request: HTTPRequest) -> SharingEngine.Visitor {
        engine.visitor(presenting: SharingCookies.guest.value(in: request))
    }

    /// The client behind `endpoint`, as the listener names it.
    func client(of endpoint: NWEndpoint) -> PeerAddress {
        RelayedPeers.Source(endpoint).flatMap { relayed?.client(behind: $0) } ?? NetworkHTTPServer.peer(of: endpoint)
    }

    private func isForGuest(_ request: HTTPRequest) -> Bool {
        switch request.path {
        case GuestPath.watch: return SharingRequestCheck.isNavigation(request)
        case GuestPath.state: return SharingRequestCheck.comesFromOwnPage(request)
        default: return false
        }
    }
}
