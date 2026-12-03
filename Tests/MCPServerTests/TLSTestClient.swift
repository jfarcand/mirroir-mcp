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
// ABOUTME: A raw TLS client on Network.framework for the public-listener tests: sends bytes, reads the reply, keeps the leaf.
// ABOUTME: It accepts any certificate and records the one served, so a test can tell which identity answered.

import Foundation
import Network
import Security
import os
@testable import mirroir_mcp

/// One TLS connection to `127.0.0.1:port`. Requests are written as given,
/// so a test controls every byte, including a request sent in parts.
final class TLSTestClient: @unchecked Sendable {

    /// How long a test waits for the connection and for a reply.
    static let timeout: TimeInterval = 10

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "tls-test-client")
    /// The DER bytes of the certificate the server presented. Kept as `Data`
    /// because `SecCertificate` is not `Sendable` in every SDK the tests build with.
    private let served = OSAllocatedUnfairLock<Data?>(initialState: nil)

    /// The certificate the server presented.
    var leaf: SecCertificate? {
        served.withLock { $0 }.flatMap { SecCertificateCreateWithData(nil, $0 as CFData) }
    }

    /// Connect and finish the handshake.
    init(port: UInt16, host: String = LoopbackListener.host) throws {
        let tls = NWProtocolTLS.Options()
        let served = self.served
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            let chain = SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue()) as? [SecCertificate]
            let der = chain?.first.map { SecCertificateCopyData($0) as Data }
            served.withLock { $0 = der }
            complete(true)
        }, queue)
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any,
                                  using: NWParameters(tls: tls))
        let ready = DispatchSemaphore(value: 0)
        let failure = OSAllocatedUnfairLock<NWError?>(initialState: nil)
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.signal()
            case .failed(let error), .waiting(let error):
                failure.withLock { $0 = error }
                ready.signal()
            default: break
            }
        }
        connection.start(queue: queue)
        guard ready.wait(timeout: .now() + Self.timeout) == .success else { throw NWError.posix(.ETIMEDOUT) }
        if let error = failure.withLock({ $0 }) { throw error }
    }

    func send(_ text: String) {
        connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in })
    }

    /// Everything the server sends until it closes, or what came before the timeout.
    func readUntilClosed() -> String {
        let done = DispatchSemaphore(value: 0)
        let received = OSAllocatedUnfairLock(initialState: Data())
        func next() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
                if let data { received.withLock { $0.append(data) } }
                if isComplete || error != nil { done.signal() } else { next() }
            }
        }
        next()
        _ = done.wait(timeout: .now() + Self.timeout)
        return String(decoding: received.withLock { $0 }, as: UTF8.self)
    }

    /// The first bytes the server sends, as soon as they arrive.
    func readSome() -> String {
        let done = DispatchSemaphore(value: 0)
        let received = OSAllocatedUnfairLock(initialState: Data())
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, _, _ in
            if let data { received.withLock { $0.append(data) } }
            done.signal()
        }
        _ = done.wait(timeout: .now() + Self.timeout)
        return String(decoding: received.withLock { $0 }, as: UTF8.self)
    }

    func close() {
        connection.cancel()
    }
}
