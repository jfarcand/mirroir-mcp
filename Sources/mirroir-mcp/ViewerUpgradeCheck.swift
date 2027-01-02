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
// ABOUTME: Judges the viewer's HTTP requests before anything is served: Host, Origin, the WebSocket upgrade and the token.
// ABOUTME: The token rides in Sec-WebSocket-Protocol as mirroir.token.<token>, is judged by the gate, and is never echoed.

import Foundation
import HelperLib

/// What the viewer's HTTP listener accepts, fixed when it starts.
struct ViewerEndpointConfig: Sendable {
    /// The port the listener is bound to (the one the browser sees in Host).
    let port: UInt16
    /// Judges the token a WebSocket presents.
    let gate: AccessGate
    /// Origins accepted besides the page's own, e.g. a `tailscale serve` URL.
    let allowedOrigins: Set<String>
}

/// The OAuth access token a viewer session was opened with, and the grant it
/// belongs to. The session lasts only while the token does: it is asked of
/// the gate again on every revocation tick, and a refusal (expiry,
/// revocation, client removal) closes the session. Its description never
/// shows the token.
struct ViewerSessionAuthority: Equatable, Sendable, CustomStringConvertible {
    /// The grant the token belongs to, whose revocation closes the session at once.
    let grantID: String
    /// The access token as presented, asked of the gate again while the session lasts.
    let bearer: String

    /// What the owner lets that grant's app do now.
    var rules: @Sendable () -> CallerRules = { .lookOnly }

    static func == (left: Self, right: Self) -> Bool {
        left.grantID == right.grantID && left.bearer == right.bearer
    }

    var description: String { "ViewerSessionAuthority(grantID: \(grantID))" }
}

/// The checks the viewer's HTTP listener applies to a request head.
enum ViewerUpgradeCheck {

    /// Where the RFB WebSocket is opened.
    static let socketPath = "/rfb"

    /// The subprotocol the server selects. The client offers it beside its
    /// token entry, so the server can answer with a name that is not the token.
    static let protocolName = "mirroir.rfb"

    /// The prefix of the subprotocol entry that carries the token.
    static let tokenPrefix = "mirroir.token."

    /// What to do with a request.
    enum Verdict: Equatable {
        /// Serve the request (a page or asset).
        case serve
        /// Switch to a WebSocket: send `switchingProtocols(acceptKey:)`. An
        /// OAuth token is the session's authority: the session ends with it.
        case upgrade(acceptKey: String, authority: ViewerSessionAuthority? = nil)
        /// Refuse with this response and close.
        case refuse(HTTPResponse)
    }

    /// The Host values a request may carry: the loopback names at `port`, and
    /// the host of every allowed origin (a proxy such as `tailscale serve`
    /// passes its own name). Anything else is a DNS-rebinding page.
    static func allowedHosts(config: ViewerEndpointConfig) -> Set<String> {
        var hosts: Set<String> = ["\(LoopbackListener.host):\(config.port)", "localhost:\(config.port)"]
        for origin in config.allowedOrigins {
            if let components = URLComponents(string: origin), let host = components.host {
                hosts.insert(components.port.map { "\(host):\($0)" } ?? host)
            }
        }
        return hosts
    }

    /// Judge a request head (its body is never read: no viewer route takes one).
    /// `/connect` judges its own methods.
    static func judge(_ request: HTTPRequest, config: ViewerEndpointConfig) -> Verdict {
        guard request.method == "GET" || request.path == ViewerConnectRoute.path else {
            return .refuse(ViewerHTTPRoutes.getOnly)
        }
        guard let host = request.headers["host"], allowedHosts(config: config).contains(host) else {
            return .refuse(.text(403, "Host is not this viewer's address."))
        }
        guard request.path == socketPath else { return .serve }

        guard let origin = request.headers["origin"] else {
            return .refuse(.text(403, "A WebSocket without an Origin is refused."))
        }
        guard origin == "http://\(host)" || config.allowedOrigins.contains(origin) else {
            return .refuse(.text(403, "Origin \(origin) is not allowed. Pass --allow-origin to accept it."))
        }
        // The loopback viewer port is reached by no relay tunnel.
        return upgrade(request, gate: config.gate, report: .ignored)
    }

    /// What the upgrade headers of a request are worth, whoever sent it.
    enum Handshake: Equatable {
        case accepted(acceptKey: String)
        case refused(HTTPResponse)
    }

    /// Check the upgrade headers and the subprotocol, and nothing else.
    static func handshake(_ request: HTTPRequest) -> Handshake {
        guard request.headers["upgrade"]?.lowercased() == "websocket",
              headerTokens(request.headers["connection"]).contains("upgrade") else {
            return .refused(.text(400, "Expected a WebSocket upgrade."))
        }
        guard request.headers["sec-websocket-version"] == WebSocketFraming.version else {
            return .refused(.text(400, "Only WebSocket version 13 is spoken.",
                                  headers: ["Sec-WebSocket-Version": WebSocketFraming.version]))
        }
        guard let key = request.headers["sec-websocket-key"], WebSocketFraming.isValidKey(key) else {
            return .refused(.text(400, "Missing or malformed Sec-WebSocket-Key."))
        }
        guard headerTokens(request.headers["sec-websocket-protocol"], lowercased: false).contains(protocolName) else {
            return .refused(.text(400, "The subprotocol \(protocolName) must be offered."))
        }
        return .accepted(acceptKey: WebSocketFraming.acceptKey(for: key))
    }

    /// Judge a WebSocket upgrade to the RFB socket whose Host and Origin the
    /// listener has already accepted: the upgrade headers, the subprotocol,
    /// then the token, which `gate` judges. A valid OAuth access token is told to `report`.
    static func upgrade(_ request: HTTPRequest, gate: AccessGate, report: HTTPAuthenticationReport) -> Verdict {
        let acceptKey: String
        switch handshake(request) {
        case .refused(let response): return .refuse(response)
        case .accepted(let key): acceptKey = key
        }
        let token = presentedToken(headerTokens(request.headers["sec-websocket-protocol"], lowercased: false))
        switch gate.admit(bearer: token) {
        case .refused:
            return .refuse(.text(401, "Missing or wrong token."))
        case .admitted(let grant):
            if grant != nil { report.authenticated() }
            var authority: ViewerSessionAuthority?
            if let grant, let token { 
                authority = ViewerSessionAuthority(grantID: grant.grantID, bearer: token,
                                                   rules: { gate.rules(for: grant.grantID) })
            }
            return .upgrade(acceptKey: acceptKey, authority: authority)
        }
    }

    /// The token in the first `mirroir.token.` entry of the offered
    /// subprotocols, or nil when there is none. Any subprotocol-name
    /// characters pass through to the gate: the loopback viewer's tokens and the
    /// base64url OAuth access tokens alike.
    static func presentedToken(_ offered: [String]) -> String? {
        offered.first { $0.hasPrefix(tokenPrefix) }.map { String($0.dropFirst(tokenPrefix.count)) }
    }

    /// The comma-separated tokens of a header value, trimmed.
    static func headerTokens(_ value: String?, lowercased: Bool = true) -> [String] {
        (value ?? "").split(separator: ",").map {
            let token = $0.trimmingCharacters(in: .whitespaces)
            return lowercased ? token.lowercased() : token
        }
    }

    /// The 101 response that completes the upgrade. It names only
    /// `protocolName`, never the token entry the client also offered.
    static func switchingProtocols(acceptKey: String) -> [UInt8] {
        Array(("HTTP/1.1 101 Switching Protocols\r\n"
            + "Upgrade: websocket\r\n"
            + "Connection: Upgrade\r\n"
            + "Sec-WebSocket-Accept: \(acceptKey)\r\n"
            + "Sec-WebSocket-Protocol: \(protocolName)\r\n\r\n").utf8)
    }
}
