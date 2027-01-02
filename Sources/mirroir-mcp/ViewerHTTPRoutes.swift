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
// ABOUTME: The viewer's HTTP routes on any NetworkHTTPServer: its page files, and the /rfb WebSocket handed to the hub.
// ABOUTME: The loopback responder judges Host, Origin and the viewer token through ViewerUpgradeCheck before anything is served.

import Foundation
import Network

/// The files the viewer's page is made of, by request path.
struct ViewerAsset: Sendable {
    let contentType: String
    let bytes: [UInt8]
}

/// What every listener serving the viewer shares: the page's responses, the
/// refusal of a method other than GET, and the switch from a judged `/rfb`
/// upgrade to an RFB session; and the whole responder of the loopback
/// viewer port.
enum ViewerHTTPRoutes {

    /// The page's Content-Security-Policy: its own files only, no inline code,
    /// its WebSocket, and no framing by another site (a framed viewer could be
    /// clicked through without the user seeing it).
    static let contentSecurityPolicy = "default-src 'none'; script-src 'self'; style-src 'self'; "
        + "img-src 'self' data: blob:; connect-src 'self' ws: wss:; base-uri 'none'; "
        + "form-action 'none'; frame-ancestors 'none'"

    /// The answer to any method but GET on a viewer path: no viewer route takes a body.
    static let getOnly = HTTPResponse.text(405, "Only GET is served here.", headers: ["Allow": "GET"])

    /// The answer to a path that is not one of the page's files.
    static let notFound = HTTPResponse.text(404, "Not found.")

    /// The response that serves one of the page's files.
    static func response(for asset: ViewerAsset) -> HTTPResponse {
        HTTPResponse(
            status: 200,
            headers: ["Content-Type": asset.contentType, "Cache-Control": "no-store",
                      "X-Content-Type-Options": "nosniff",
                      "Content-Security-Policy": contentSecurityPolicy],
            body: Data(asset.bytes))
    }

    /// Complete an accepted upgrade on `connection` and run an RFB session
    /// over it. `leftover` holds the bytes read past the upgrade request;
    /// `queue` is the one the connection was started on; `principal` is who opened the session.
    /// `abort` drops the relay's stream under the connection, when a relay carries it.
    static func openSession(on connection: NWConnection, acceptKey: String, leftover: [UInt8],
                            queue: DispatchQueue, hub: ViewerHub, principal: ViewerPrincipal,
                            kind: String = "web", abort: (@Sendable () -> Void)? = nil) {
        connection.send(content: Data(ViewerUpgradeCheck.switchingProtocols(acceptKey: acceptKey)),
                        completion: .contentProcessed { _ in })
        let transport = NetworkViewerTransport(connection: connection, framing: .webSocket, queue: queue,
                                               initialBytes: leftover,
                                               maxMessageBytes: principal.guest == nil
                                                   ? WebSocketFrameParser.defaultMaxMessageBytes
                                                   : GuestWatchPolicy.maxMessageBytes,
                                               abort: abort)
        do {
            let session = try RFBClientSession(hub: hub, transport: transport, auth: .preAuthenticatedToken,
                                               kind: kind, throttle: nil, principal: principal)
            session.start()
        } catch {
            DebugLog.persist("viewer", "WebSocket session refused: \(error)")
            connection.cancel()
        }
    }

    /// The protocol switch a judged `/rfb` request earns: a refusal (passed
    /// through `wrap`, which adds what the listener puts on every answer), or
    /// the hand-off of its connection to an RFB session on `hub`. A `.serve`
    /// verdict keeps the request in HTTP.
    ///
    /// - Parameter withoutToken: Who a session admitted without an OAuth token
    ///   belongs to. Nil where every session has one: an upgrade without is refused.
    static func handOff(_ verdict: ViewerUpgradeCheck.Verdict, hub: ViewerHub, logLabel: String,
                        wrap: (HTTPResponse) -> HTTPResponse = { $0 },
                        withoutToken: ViewerPrincipal? = nil) -> HTTPUpgrade? {
        switch verdict {
        case .refuse(let response):
            DebugLog.log("viewer", "\(logLabel) refused: \(response.status)")
            return .refused(wrap(response))
        case .serve:
            return nil
        case .upgrade(let acceptKey, let authority):
            guard let principal = authority.map(ViewerPrincipal.application) ?? withoutToken else {
                return .refused(wrap(.text(401, "Missing or wrong token.")))
            }
            return .accepted { connection, leftover, queue in
                openSession(on: connection, acceptKey: acceptKey, leftover: leftover, queue: queue, hub: hub,
                            principal: principal)
            }
        }
    }

    /// Every path the loopback viewer port answers with anything but 404: the page's files and its WebSocket and `/connect`.
    static func loopbackPaths(assets: [String: ViewerAsset]) -> [String] {
        ([ViewerUpgradeCheck.socketPath, ViewerConnectRoute.path] + assets.keys).sorted()
    }

    /// The responder of the loopback viewer port. `/rfb` is judged whole by
    /// `ViewerUpgradeCheck.judge` (method, Host, Origin, upgrade headers,
    /// token); any other path has its method and Host judged on the head,
    /// then is `/connect`, where a browser is let in, a file of `assets` or 404.
    ///
    /// - Parameter endpoint: The port, gate and extra origins, read on every
    ///   request so the Host rule names the port actually bound.
    static func loopbackResponder(endpoint: @escaping @Sendable () -> ViewerEndpointConfig, access: ViewerAccess,
                                  hub: ViewerHub, assets: [String: ViewerAsset]) -> HTTPResponder {
        HTTPResponder(
            refuse: { request, _ in
                // `/rfb` never reaches here: `upgrade` runs first on every head
                // and answers every `/rfb` request itself.
                let config = endpoint()
                switch ViewerUpgradeCheck.judge(request, config: config) {
                case .refuse(let response):
                    DebugLog.log("viewer", "HTTP \(request.method) \(request.path) refused: \(response.status)")
                    return response
                case .serve, .upgrade:
                    if request.path == ViewerConnectRoute.path {
                        return ViewerConnectRoute.refusal(of: request, config: config)
                    }
                    return assets[request.path] == nil ? notFound : nil
                }
            },
            respond: { request, _ in
                if request.path == ViewerConnectRoute.path {
                    return .whole(ViewerConnectRoute.respond(to: request, access: access))
                }
                return .whole(assets[request.path].map(response(for:)) ?? notFound)
            },
            upgrade: { request, _ in
                guard request.path == ViewerUpgradeCheck.socketPath else { return nil }
                let token = ViewerUpgradeCheck.presentedToken(
                    ViewerUpgradeCheck.headerTokens(request.headers["sec-websocket-protocol"], lowercased: false))
                return handOff(ViewerUpgradeCheck.judge(request, config: endpoint()), hub: hub,
                               logLabel: "loopback WebSocket", withoutToken: .browser(isStillLetIn: { access.admits(token) }))
            })
    }
}
