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
// ABOUTME: Who a tool call comes from, as the server itself established it: the owner, the viewer or one OAuth grant.
// ABOUTME: Active target, sessions, recordings and the state a reply quotes back are kept per caller, never shared.

import Foundation
import HelperLib

/// The party behind a tool call. Every admitted caller may drive the phone,
/// but what one caller sent or chose is not another's to read back or change:
/// the target it switched to, its sessions, and state that a reply quotes are
/// keyed by this. Nothing a request carries sets it: the grant comes
/// from the access token the listener verified, and the viewer's scope is
/// bound by the viewer alone.
enum ToolCaller: Hashable, Sendable {
    /// The one owner: stdio, or the static serve token on loopback.
    case owner
    /// The live viewer, whose input is tool calls too.
    case viewer
    /// A client holding an access token of this OAuth grant.
    case grant(String)

    /// The caller of the tool call being served on this thread. Bound by
    /// `MCPServer` around the whole call, so its checks, its route and its
    /// handler all act for the same caller; the owner outside any call (the
    /// CLI's own replays, startup).
    @TaskLocal static var current: ToolCaller = .owner

    /// The caller of the call running on this thread under `call`.
    static func of(_ call: MCPCallControl) -> ToolCaller {
        if ViewerCallScope.current != nil { return .viewer }
        return call.caller.map(ToolCaller.grant) ?? .owner
    }

    /// The caller as a line of the activity log names it: an app by the id of
    /// its grant, which opens nothing and is the one `mirroir-mcp auth list` shows.
    var activityName: String {
        switch self {
        case .owner: return "owner"
        case .viewer: return "viewer"
        case .grant(let id): return "app:" + id
        }
    }
}
