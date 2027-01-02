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
// ABOUTME: System-boundary protocols of the live viewer: the byte pipe under one RFB client, the tool loop its input runs on, a hub client.
// ABOUTME: TCP and WebSocket implement the pipe; the serve loop implements the tool calls; tests put doubles in both places.

import CoreGraphics
import Foundation
import HelperLib

/// The byte pipe under one RFB client: a raw TCP socket for native VNC
/// clients, WebSocket binary messages for the browser page.
protocol ViewerTransport: AnyObject, Sendable {
    /// Start reading. `receive` gets the client's RFB bytes in order, in
    /// whatever chunks they arrive; `closed` runs once when the pipe ends,
    /// whoever ended it. Neither runs after `close()` returns, except one
    /// already running.
    func start(receive: @escaping @Sendable ([UInt8]) -> Void, closed: @escaping @Sendable () -> Void)
    /// Send RFB bytes. `completion` runs once they left or the send failed.
    func send(_ bytes: [UInt8], completion: @escaping @Sendable () -> Void)
    /// End the pipe; `closed` follows. What was already sent still leaves.
    /// `reason` is told to a browser page.
    func close(_ reason: ViewerCloseReason)
    /// End the pipe now: nothing already handed over is sent any more, and the client is told nothing.
    func cut()
    /// Send a few bytes the client's side answers by itself, so a still picture does not look like a dead connection.
    func keepAlive()
}

/// Why a page's connection is closed, as the WebSocket close code says it.
enum ViewerCloseReason: UInt16, Sendable {
    case normal = 1000
    /// Another page of the same guest took over: this one must not come back by itself.
    case replaced = 4001
}

/// What one viewer tool call answered.
struct ViewerToolResult: Equatable, Sendable {
    /// The reply text, or the refusal when `isError`.
    let text: String
    /// The tool refused or failed.
    let isError: Bool

    /// The answer to viewer input that an agent's tool call overtook: it is
    /// not run, because the screen it was aimed at may no longer be showing.
    static let overtakenByAgent = ViewerToolResult(
        text: "An agent is driving the phone, so the viewer's input was dropped, not run.",
        isError: true)

    /// The answer to viewer input while iPhone Mirroring is paused. The
    /// status already says the mirror is paused, so the page does not repeat it.
    static let pausedByMirroring = ViewerToolResult(
        text: "iPhone Mirroring is paused, so the viewer's input was not sent. Press Resume.",
        isError: true)
}

/// Runs viewer input as MCP tool calls, one at a time, in the same order as
/// every other client's calls: permissions, guards and the activity log apply
/// to the viewer exactly as to an agent.
protocol ViewerToolCalling: Sendable {
    /// Call `tool` with `arguments` and wait for its answer. `frameWindowSize`
    /// is the window size, in points, of the frame the viewer computed the
    /// call's coordinates on; a point action is refused when the live window
    /// has another size. Nil for calls with no coordinates.
    ///
    /// `admit` is asked on the calling turn's thread, just before the call
    /// runs; when it answers false the call is not run and the answer is
    /// `ViewerToolResult.overtakenByAgent`.
    func call(tool: String, arguments: [String: JSONValue], frameWindowSize: CGSize?,
              admit: @escaping @Sendable () -> Bool) -> ViewerToolResult

    /// Resume a paused iPhone Mirroring session, in turn with every other
    /// call, without taking the Mac's front or pointer. `admit` works as for `call`.
    func resume(admit: @escaping @Sendable () -> Bool) -> ViewerToolResult

    /// Whether a call to `tool` would pass the permission policy and the
    /// owner's pause. The viewer's clipboard runs no tool call, so it asks
    /// here: text pasted into the page goes to the phone as `type_text` would,
    /// text the phone copied is read as `read_clipboard` would.
    func permits(_ tool: String) -> Bool
}

extension ViewerToolCalling {
    /// `call` for input that always runs.
    func call(tool: String, arguments: [String: JSONValue], frameWindowSize: CGSize?) -> ViewerToolResult {
        call(tool: tool, arguments: arguments, frameWindowSize: frameWindowSize, admit: { true })
    }
}

/// The open connections of guests, as the part of serve that ends shares needs them.
protocol GuestConnections: AnyObject, Sendable {
    /// Cut every connection of the share `share`, or of every share when it is nil.
    func cutGuests(of share: ShareID?)
}

/// What one connected client is told by the hub, on any thread.
protocol ViewerHubClient: AnyObject, Sendable {
    /// Identifies the client inside the hub.
    var clientID: UInt64 { get }
    /// A newer frame is available from `ViewerHub.latestFrame`.
    func frameAvailable()
    /// A new H.264 frame, for a client that asked for H.264.
    func encodedFrame(_ frame: EncodedVideoFrame)
    /// The encoder cannot run: send pixels instead.
    func videoUnavailable()
    /// The status or the desktop name changed.
    func statusChanged()
    /// The phone copied text, which reached the Mac's pasteboard.
    func cutText(_ text: String)
    /// Who the client is.
    var principal: ViewerPrincipal { get }
    /// An application's token no longer admits it (expired, revoked, its client removed): the client must close.
    func authorityEnded()
    /// Whoever is behind the client is no longer let in: the client must close.
    func letInNoMore()
    /// Another session of the same share took this one's place, which is already free.
    func replacedByAnother()
    /// The share ended: close at once, with nothing more sent.
    func cutOff()
}
