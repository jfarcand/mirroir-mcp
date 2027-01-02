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
// ABOUTME: Routes the one public HTTPS listener by path: /mcp, the OAuth endpoints and metadata, and the viewer's page and socket.
// ABOUTME: Host must be the public URL's authority everywhere; the static serve token is never a credential here.

import Foundation
import HelperLib

/// What the public listener serves.
struct PublicRoutes: Sendable {
    /// The URL clients reach the listener by.
    let publicURL: PublicURL
    /// Answers the well-known documents and `/oauth/*`.
    let authorization: any AuthorizationServing
    /// The MCP endpoint, its gate an OAuth one.
    let mcp: MCPHTTPEndpoint.Config
    /// Answers an MCP request that passed every head check.
    let mcpReply: @Sendable (HTTPRequest, any HTTPExchangeChannel) -> HTTPReply
    /// The viewer, when serve runs it.
    let viewer: PublicViewerRoutes?
    /// The guests the owner shares the iPhone with, with the viewer or without.
    let guests: GuestRoutes?
    /// Where the owner's browser sees and ends sharing.
    let owner: OwnerRoutes?
}

/// The viewer's part of the public listener.
struct PublicViewerRoutes: Sendable {
    let hub: ViewerHub
    /// Judges the access token the WebSocket presents.
    let gate: AccessGate
}

/// Builds the public listener's responder. Paths, in the order they are judged:
/// - every path: Host must be the public URL's authority (421 otherwise);
/// - the authorization server's own paths, on the authorization lane, bodies capped;
/// - `/mcp`, through `MCPHTTPEndpoint` with the OAuth gate;
/// - with the viewer on, `/viewer/` and its files, and the `/rfb` WebSocket,
///   whose Origin must be exactly the public URL's origin;
/// - the guests' paths (`GuestRoutes`), on a lane of their own;
/// - the owner's sharing page (`OwnerRoutes`), on the authorization lane, so that no guest holds up an End;
/// - anything else: 404.
/// Every response carries `Strict-Transport-Security`.
enum PublicListenerRouter {

    /// Where the viewer's page lives on the public listener.
    static let viewerPrefix = "/viewer"

    /// One year, the HSTS lifetime browsers expect of a site that is https only.
    static let strictTransportSecurity = "max-age=31536000"

    /// Every path the public listener answers with anything but 404: the
    /// authorization server's, `/mcp`, and with the viewer on its page, its
    /// files and its WebSocket.
    static func servedPaths(_ routes: PublicRoutes) -> [String] {
        var paths = routes.authorization.paths + [MCPHTTPEndpoint.path]
        if routes.viewer != nil {
            paths += [viewerPrefix, ViewerUpgradeCheck.socketPath] + ViewerAssets.files(under: viewerPrefix).keys
        }
        if routes.guests != nil { paths += GuestRoutes.paths }
        if routes.owner != nil { paths += OwnerRoutes.paths }
        return paths.sorted()
    }

    static func responder(_ routes: PublicRoutes) -> HTTPResponder {
        let assets = routes.viewer == nil ? [:] : ViewerAssets.files(under: viewerPrefix)
        return HTTPResponder(
            refuse: { request, report in
                refusal(request, routes: routes, assets: assets, report: report).map(secured)
            },
            respond: { request, channel in
                switch answer(request, routes: routes, assets: assets, channel: channel) {
                case .whole(let response): return .whole(secured(response))
                case .streamEnded: return .streamEnded
                }
            },
            lane: { request in
                if routes.guests?.owns(path: request.path) == true { return .guest }
                return routes.authorization.owns(path: request.path) || routes.owner?.owns(path: request.path) == true
                    || isViewerPage(request.path, assets: assets)
                    ? .authorization : .device
            },
            upgrade: { request, report in upgrade(request, routes: routes, report: report) })
    }

    /// The refusal a request earns from its head, or nil to read its body. A
    /// valid access token on `/mcp` is told to `report`.
    static func refusal(_ request: HTTPRequest, routes: PublicRoutes, assets: [String: ViewerAsset],
                        report: HTTPAuthenticationReport) -> HTTPResponse? {
        guard routes.publicURL.accepts(hostHeader: request.headers["host"]) else {
            return .text(421, "This listener answers for \(routes.publicURL.authority) only.")
        }
        if routes.authorization.owns(path: request.path) {
            let length = request.headers["content-length"].flatMap(Int.init) ?? 0
            guard length <= TimingConstants.oauthMaxBodyBytes else { return OAuthHTTP.bodyTooLarge }
            return nil
        }
        if request.path == MCPHTTPEndpoint.path {
            return MCPHTTPEndpoint.refusalBeforeBody(request, config: routes.mcp, report: report)
        }
        if isViewerPage(request.path, assets: assets) {
            guard request.method == "GET" else { return ViewerHTTPRoutes.getOnly }
            // The viewer's files are public: a body sent with one is never read, so never waited for.
            let length = request.headers["content-length"].flatMap(Int.init) ?? 0
            return length > 0 ? .text(413, "A request for the viewer's files carries no body.") : nil
        }
        if let guests = routes.guests, guests.owns(path: request.path) {
            return guests.refusal(of: request, report: report)
        }
        if let owner = routes.owner, owner.owns(path: request.path) { return owner.refusal(of: request, report: report) }
        return .text(404, "Not found.")
    }

    /// The answer to a request that passed `refusal`.
    static func answer(_ request: HTTPRequest, routes: PublicRoutes, assets: [String: ViewerAsset],
                       channel: any HTTPExchangeChannel) -> HTTPReply {
        if routes.authorization.owns(path: request.path) {
            return .whole(routes.authorization.respond(to: request, peer: channel.peer))
        }
        if request.path == viewerPrefix {
            return .whole(HTTPResponse(status: 302, headers: ["Location": viewerPrefix + "/"]))
        }
        if let asset = assets[request.path] {
            return .whole(ViewerHTTPRoutes.response(for: asset))
        }
        if let guests = routes.guests, guests.owns(path: request.path) {
            return .whole(guests.respond(to: request, peer: channel.peer))
        }
        if let owner = routes.owner, owner.owns(path: request.path) {
            return .whole(owner.respond(to: request, peer: channel.peer))
        }
        return routes.mcpReply(request, channel)
    }

    /// The WebSocket to the viewer or to a guest's picture: nil for any other path, or one that is not served.
    /// A valid access token is told to `report`.
    static func upgrade(_ request: HTTPRequest, routes: PublicRoutes,
                        report: HTTPAuthenticationReport) -> HTTPUpgrade? {
        if request.path == GuestPath.socket, let guests = routes.guests, request.method == "GET",
           routes.publicURL.accepts(hostHeader: request.headers["host"]) {
            switch GuestWatchEndpoint.upgrade(request, routes: guests, report: report) {
            case .refused(let response): return .refused(secured(response))
            case .accepted(let takeOver): return .accepted(takeOver)
            }
        }
        guard request.path == ViewerUpgradeCheck.socketPath, let viewer = routes.viewer else { return nil }
        guard routes.publicURL.accepts(hostHeader: request.headers["host"]) else {
            return .refused(secured(.text(421, "This listener answers for \(routes.publicURL.authority) only.")))
        }
        guard request.method == "GET" else {
            return .refused(secured(ViewerHTTPRoutes.getOnly))
        }
        guard request.headers["origin"] == routes.publicURL.origin else {
            return .refused(secured(.text(403, "A WebSocket is accepted from \(routes.publicURL.origin) only.")))
        }
        return ViewerHTTPRoutes.handOff(ViewerUpgradeCheck.upgrade(request, gate: viewer.gate, report: report),
                                        hub: viewer.hub, logLabel: "public WebSocket", wrap: secured)
    }

    private static func isViewerPage(_ path: String, assets: [String: ViewerAsset]) -> Bool {
        !assets.isEmpty && (path == viewerPrefix || assets[path] != nil)
    }

    /// `response` with the HSTS header every public answer carries.
    static func secured(_ response: HTTPResponse) -> HTTPResponse {
        var response = response
        response.headers["Strict-Transport-Security"] = strictTransportSecurity
        return response
    }
}
