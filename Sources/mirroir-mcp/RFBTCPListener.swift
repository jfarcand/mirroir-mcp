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
// ABOUTME: The native VNC port: RFB straight over TCP on 127.0.0.1, VNC Authentication with the viewer password only.
// ABOUTME: Screen Sharing, TigerVNC and other VNC apps reach it through an ssh or Tailscale tunnel; wrong guesses are braked.

import Foundation
import Network

/// Accepts native VNC clients on loopback and hands each one to an
/// `RFBClientSession` that offers security type 2 alone (never None).
final class RFBTCPListener: @unchecked Sendable {

    private let port: UInt16
    private let password: String
    private let hub: ViewerHub
    private let throttle: AuthThrottle
    private let onFailure: @Sendable (String) -> Void
    private let queue = DispatchQueue(label: "mirroir.viewer.vnc")
    private let lock = NSLock()
    private var listener: NWListener?

    /// - Parameters:
    ///   - port: The loopback port; 0 lets the system choose.
    ///   - password: The VNC password (`ViewerPassword`); never logged.
    ///   - onFailure: Called when a listener that had started stops serving.
    init(port: UInt16, password: String, hub: ViewerHub, throttle: AuthThrottle = AuthThrottle(),
         onFailure: @escaping @Sendable (String) -> Void) {
        self.port = port
        self.password = password
        self.hub = hub
        self.throttle = throttle
        self.onFailure = onFailure
    }

    /// The port actually bound, once started.
    var boundPort: UInt16? { lock.withLock { listener?.port?.rawValue } }

    /// Bind and start accepting.
    ///
    /// - Throws: `HTTPServerError` when the port cannot be bound.
    func start() throws {
        let started = try ListenerMode.loopback(port: port).start(
            queue: queue,
            newConnection: { [weak self] connection in self?.accept(connection) },
            onFailure: onFailure)
        lock.withLock { listener = started }
    }

    func stop() {
        lock.withLock {
            ListenerMode.stop(listener)
            listener = nil
        }
    }

    private func accept(_ connection: NWConnection) {
        let transport = NetworkViewerTransport(connection: connection, framing: .raw, queue: queue)
        do {
            let session = try RFBClientSession(hub: hub, transport: transport, auth: .vncPassword(password),
                                               kind: "vnc", throttle: throttle, principal: .owner)
            session.start()
        } catch {
            DebugLog.persist("viewer", "VNC connection refused: \(error)")
            connection.cancel()
        }
    }
}
