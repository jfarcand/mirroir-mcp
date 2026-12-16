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
// ABOUTME: The TLS-ALPN-01 responder: a loopback TLS listener that presents the challenge certificate with ALPN acme-tls/1 only.
// ABOUTME: Bound only while one authorization is pending; each validator's connection is closed once its handshake is done.

import CryptoKit
import Foundation
import HelperLib
import Network

/// Serves one challenge certificate on `127.0.0.1` at a time.
final class ACMEChallengeResponder: ACMEChallengeServing, @unchecked Sendable {
    // @unchecked Sendable: `listener` is guarded by `lock`; connections live on `queue`.

    /// The only application protocol the responder negotiates (RFC 8737 section 6.2).
    static let applicationProtocol = "acme-tls/1"
    /// Seconds a validator's connection may take to finish its handshake.
    static let handshakeTimeout: TimeInterval = 30

    private let queue = DispatchQueue(label: "mirroir.acme.responder")
    private let lock = NSLock()
    private var listener: NWListener?
    /// Told the port while a certificate is served, and nil once it is not.
    private let onPort: @Sendable (UInt16?) -> Void

    init(onPort: @escaping @Sendable (UInt16?) -> Void) {
        self.onPort = onPort
    }

    /// Bind a fresh listener presenting `certificate` (DER) with `key`, replacing any earlier one.
    ///
    /// - Returns: The loopback port it is bound to.
    /// - Throws: `TLSIdentityLoader.LoadError` when the pair is not an identity, `HTTPServerError` when nothing binds.
    @discardableResult
    func serve(certificate: [UInt8], key: P256.Signing.PrivateKey) throws -> UInt16 {
        stop()
        let identity = try TLSIdentityLoader.identity(
            certificatePEM: ACMECertificateBuilder.pem(certificate, label: "CERTIFICATE"),
            keyPEM: key.pemRepresentation)
        let fresh = try ListenerMode.challengeTLS(identity: identity).start(
            queue: queue, newConnection: { [weak self] in self?.accept($0) },
            // A responder that stops serving fails its validation, which the order reports.
            onFailure: { DebugLog.persist("acme", "the challenge listener stopped: \($0)") })
        guard let port = fresh.port?.rawValue else {
            fresh.cancel()
            throw HTTPServerError.failed("the challenge listener has no port")
        }
        lock.withLock { listener = fresh }
        onPort(port)
        return port
    }

    /// Stop presenting the certificate; streams that offer acme-tls/1 are refused from now on.
    func stop() {
        let old = lock.withLock { () -> NWListener? in
            defer { listener = nil }
            return listener
        }
        guard let old else { return }
        onPort(nil)
        old.cancel()
    }

    /// The validator only needs the handshake: once it is done the connection is closed,
    /// and one that stalls is dropped after the handshake timeout.
    private func accept(_ connection: NWConnection) {
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .waiting:
                connection.cancel()
            default:
                break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + Self.handshakeTimeout) { connection.cancel() }
    }
}
