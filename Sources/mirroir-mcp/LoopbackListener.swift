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
// ABOUTME: The one way serve opens a TCP listener: bound to 127.0.0.1 only, started and confirmed before returning.
// ABOUTME: The MCP endpoint, the viewer's page and WebSocket, and the native VNC port all listen through it.

import Foundation
import Network
import os

/// Opens TCP listeners on loopback. The address is fixed here, not a
/// parameter: every port serve opens carries a token, a password or screen
/// contents in clear text, which is safe on loopback and nowhere else.
enum LoopbackListener {

    /// The only address a listener binds.
    static let host = "127.0.0.1"

    /// How long `start` waits for the listener to bind.
    static let startTimeout: TimeInterval = 5

    /// The address a listener is told to bind.
    static func localEndpoint(port: UInt16) -> NWEndpoint {
        .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any)
    }

    /// TCP parameters that bind loopback and accept local peers only.
    static func parameters(port: UInt16) -> NWParameters {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = localEndpoint(port: port)
        parameters.acceptLocalOnly = true
        return parameters
    }

    /// Bind `port` on loopback and start accepting on `queue`. Returns once the
    /// listener is ready, or throws when it could not bind.
    ///
    /// - Parameters:
    ///   - port: The port; 0 lets the system choose a free one.
    ///   - newConnection: Called on `queue` for each accepted connection.
    ///   - onFailure: Called with the reason when a listener that had started
    ///     stops serving.
    /// - Throws: `HTTPServerError.portInUse` when another process holds the
    ///   port, `HTTPServerError.failed` otherwise.
    static func start(port: UInt16, queue: DispatchQueue,
                      newConnection: @escaping @Sendable (NWConnection) -> Void,
                      onFailure: @escaping @Sendable (String) -> Void) throws -> NWListener {
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters(port: port))
        } catch {
            throw HTTPServerError.failed(error.localizedDescription)
        }

        let ready = DispatchSemaphore(value: 0)
        let startFailure = OSAllocatedUnfairLock(initialState: NWError?.none)
        let answered = OSAllocatedUnfairLock(initialState: false)
        listener.stateUpdateHandler = { state in
            // A port another process holds is reported as `failed` or, on some
            // systems, as `waiting`: either way the listener is not serving.
            let failure: NWError?
            switch state {
            case .ready: failure = nil
            case .failed(let error), .waiting(let error): failure = error
            default: return
            }
            let first = answered.withLock { seen -> Bool in
                defer { seen = true }
                return !seen
            }
            if first {
                startFailure.withLock { $0 = failure }
                ready.signal()
            } else if let failure {
                // It had started, and no longer serves: the owner decides
                // what to do with a server nobody can reach.
                onFailure(failure.localizedDescription)
            }
        }
        listener.newConnectionHandler = newConnection
        listener.start(queue: queue)

        guard ready.wait(timeout: .now() + startTimeout) == .success else {
            listener.cancel()
            throw HTTPServerError.failed("no answer from the network stack after \(Int(startTimeout)) s")
        }
        if let error = startFailure.withLock({ $0 }) {
            listener.cancel()
            if case .posix(let code) = error, code == .EADDRINUSE {
                throw HTTPServerError.portInUse(port)
            }
            throw HTTPServerError.failed(error.localizedDescription)
        }
        return listener
    }

    /// Stop a listener started here; its handlers are dropped first so no
    /// failure is reported for a stop that was asked for.
    static func stop(_ listener: NWListener?) {
        listener?.stateUpdateHandler = nil
        listener?.cancel()
    }
}
