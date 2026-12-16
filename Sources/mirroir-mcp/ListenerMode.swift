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
// ABOUTME: Where a serve listener binds: loopback in clear text, or every interface behind TLS for public mode.
// ABOUTME: The one routine that binds a listener, waits until it serves, and cancels it, for every port serve opens.

import Foundation
import Network
import os

/// How a listener binds. An enum, not a flag: a listener is either on
/// loopback, where clear text is safe, or public, where TLS is mandatory.
enum ListenerMode: @unchecked Sendable {
    // @unchecked Sendable: `TLSIdentity` wraps immutable Security objects.

    /// `127.0.0.1` only, plain TCP.
    case loopback(port: UInt16)
    /// Every interface, TLS 1.2 or later with `identity`. With `relayed`, a
    /// loopback connection the relay tunnel announced there starts with a
    /// PROXY protocol v2 header, read before TLS.
    case publicTLS(port: UInt16, identity: TLSIdentity, relayed: RelayedPeers? = nil)
    /// `127.0.0.1` only, on a port the system chooses, TLS 1.2 or later with a
    /// TLS-ALPN-01 challenge certificate and ALPN `acme-tls/1` alone.
    case challengeTLS(identity: TLSIdentity)

    /// How long `start` waits for the listener to bind, and `cancel` for it to let go.
    static let startTimeout: TimeInterval = 5

    /// The port asked for; 0 lets the system choose a free one.
    var port: UInt16 {
        switch self {
        case .loopback(let port), .publicTLS(let port, _, _): return port
        case .challengeTLS: return 0
        }
    }

    /// The same mode on `port`.
    func on(port: UInt16) -> ListenerMode {
        switch self {
        case .loopback: return .loopback(port: port)
        case .publicTLS(_, let identity, let relayed): return .publicTLS(port: port, identity: identity, relayed: relayed)
        case .challengeTLS: return self
        }
    }

    /// The parameters a listener in this mode is created with.
    var parameters: NWParameters {
        switch self {
        case .loopback(let port): return LoopbackListener.parameters(port: port)
        case .publicTLS(_, let identity, let relayed): return TLSListener.parameters(identity: identity, relayed: relayed)
        case .challengeTLS(let identity): return TLSListener.challengeParameters(identity: identity)
        }
    }

    /// Bind and start accepting on `queue`. Returns once the listener is
    /// ready, or throws when it could not bind.
    ///
    /// - Parameters:
    ///   - newConnection: Called on `queue` for each accepted connection.
    ///   - onFailure: Called with the reason when a listener that had started
    ///     stops serving.
    /// - Throws: `HTTPServerError.portInUse` when another process holds the
    ///   port, `HTTPServerError.failed` otherwise.
    func start(queue: DispatchQueue,
               newConnection: @escaping @Sendable (NWConnection) -> Void,
               onFailure: @escaping @Sendable (String) -> Void) throws -> NWListener {
        let listener: NWListener
        do {
            if case .publicTLS(let port, _, _) = self, port != 0, let fixed = NWEndpoint.Port(rawValue: port) {
                listener = try NWListener(using: parameters, on: fixed)
            } else {
                listener = try NWListener(using: parameters)
            }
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

        guard ready.wait(timeout: .now() + Self.startTimeout) == .success else {
            listener.cancel()
            throw HTTPServerError.failed("no answer from the network stack after \(Int(Self.startTimeout)) s")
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

    /// Stop `listener` and wait until the system has let go of its port, so
    /// the same port can be bound again at once. Must not be called on the
    /// listener's own queue. Returns false when the port was not released in time.
    @discardableResult
    static func stopAndWait(_ listener: NWListener) -> Bool {
        let released = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .cancelled = state { released.signal() }
        }
        listener.cancel()
        return released.wait(timeout: .now() + startTimeout) == .success
    }
}
