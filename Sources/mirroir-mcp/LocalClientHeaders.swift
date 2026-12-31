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
// ABOUTME: How `mirroir connect` tells the agent which app of this Mac a call comes from: two headers on each request.
// ABOUTME: A claim, not a credential: it lets the owner be asked about an app, and names who asks.

import Foundation
import HelperLib

/// The headers that carry a `LocalClient`.
enum LocalClientHeaders {
    private static let nameHeader = "mirroir-client-name"
    private static let sessionHeader = "mirroir-client-session"

    static func fields(for client: LocalClient) -> [String: String] {
        var fields = [sessionHeader: client.session]
        // Cut as it will be shown, so a long name never makes a header too long.
        fields[nameHeader] = LocalAsker.shownName(client.name)
        return fields
    }

    /// The client `headers` name, or nil without a session `connect` made.
    static func client(in headers: [String: String]) -> LocalClient? {
        guard let session = headers[sessionHeader], UUID(uuidString: session) != nil else { return nil }
        return LocalClient(name: headers[nameHeader].map(MCPHTTPEndpoint.decodedHeaderValue), session: session)
    }

    /// The name `request` gives its client: in the handshake, or in the `_meta` of a stateless request.
    static func name(in request: JSONRPCRequest) -> String? {
        name(in: request.method == "initialize" ? request.params?.member("clientInfo")
            : request.params?.member("_meta")?.member(MCPServer.MetaKey.clientInfo))
    }

    /// The name of an MCP `Implementation`, the one made for people first.
    static func name(in implementation: JSONValue?) -> String? {
        implementation?.member("title")?.asString() ?? implementation?.member("name")?.asString()
    }
}
