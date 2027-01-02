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
// ABOUTME: The loopback viewer's /connect: a one-time link or the owner's yes on the Mac becomes a viewer token.
// ABOUTME: Only the loopback listener has it; asking the owner takes a page opened at this Mac's own address.

import Foundation
import HelperLib

/// Answers `/connect` on the loopback viewer port.
///
/// - `POST` with `Authorization: Mirroir-Link <code>` trades a link's code for a token.
/// - `POST` without it asks the owner.
/// - `GET` with `Authorization: Bearer <token>` says where that token stands.
/// - `DELETE` with it forgets the token.
enum ViewerConnectRoute {

    static let path = "/connect"
    static let linkScheme = "Mirroir-Link "
    static let bearerScheme = "Bearer "

    private static let methods: Set<String> = ["GET", "POST", "DELETE"]

    /// Judge the head of a request to `path` whose Host was accepted; nil lets it through.
    static func refusal(of request: HTTPRequest, config: ViewerEndpointConfig) -> HTTPResponse? {
        guard methods.contains(request.method) else {
            return .text(405, "Not a method of this path.", headers: ["Allow": methods.sorted().joined(separator: ", ")])
        }
        let origin = request.headers["origin"]
        let isOwn = request.headers["host"].map { origin == "http://\($0)" } ?? false
        // A browser names the origin of every POST: another site's page is told apart by it.
        if request.method == "POST" {
            guard let origin, isOwn || config.allowedOrigins.contains(origin) else {
                return .text(403, "Origin is not this viewer's address.")
            }
            // A page reached through a proxy may be anywhere: it cannot put a question on the Mac.
            if credential(request, scheme: linkScheme) == nil, !isOwn || !isLoopback(request, config: config) {
                return .text(403, "Open the viewer with a link from this Mac: mirroir-mcp \(ViewerCommand.commandName) --print.")
            }
        }
        return nil
    }

    /// Answer a request `refusal` let through.
    static func respond(to request: HTTPRequest, access: ViewerAccess) -> HTTPResponse {
        switch request.method {
        case "POST":
            if let code = credential(request, scheme: linkScheme) {
                guard let token = access.redeem(code) else { return unknown }
                return json(200, ["token": token, "state": ViewerAccess.State.allowed.rawValue])
            }
            switch access.ask() {
            case .asking(let token, let number):
                return json(200, ["token": token, "number": number, "state": ViewerAccess.State.waiting.rawValue])
            case .notAsked(let reason):
                return json(429, ["error": reason])
            }
        case "DELETE":
            if let token = credential(request, scheme: bearerScheme) { access.end(token) }
            return json(200, [:])
        default:
            guard let token = credential(request, scheme: bearerScheme), let state = access.state(of: token) else {
                return unknown
            }
            return json(200, ["state": state.rawValue])
        }
    }

    private static let unknown = json(401, ["error": "Not known to this mirroir."])

    /// Whether the Host is one of the listener's own two names, not a proxy's.
    private static func isLoopback(_ request: HTTPRequest, config: ViewerEndpointConfig) -> Bool {
        ["\(LoopbackListener.host):\(config.port)", "localhost:\(config.port)"].contains(request.headers["host"])
    }

    private static func credential(_ request: HTTPRequest, scheme: String) -> String? {
        guard let value = request.headers["authorization"], value.hasPrefix(scheme) else { return nil }
        return String(value.dropFirst(scheme.count))
    }

    private static func json(_ status: Int, _ body: [String: String]) -> HTTPResponse {
        guard let data = try? JSONEncoder().encode(body) else { return .text(500, "The answer could not be written.") }
        var response = HTTPResponse.json(status, data)
        response.headers["Cache-Control"] = "no-store"
        return response
    }
}
