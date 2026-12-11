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
// ABOUTME: A small HTTPS server for tests: serve's own TLS listener on an ephemeral loopback port with a throwaway CA,
// ABOUTME: answering each request with what the test's handler returns, and counting what it received.

import Foundation
import XCTest
@testable import mirroir_mcp

/// An HTTPS endpoint a client under test talks to. It is the production
/// `NetworkHTTPServer` in public TLS mode, so the client meets a real TLS
/// handshake; only the certificate's CA (`anchor`) is the test's own.
final class HTTPSTestStub: @unchecked Sendable {

    let certificates: TLSTestCertificates
    /// The root the stub's certificate chains to.
    let anchor: SecCertificate
    private let server: NetworkHTTPServer
    private let log: RequestLog

    /// The port bound.
    let port: UInt16
    /// `https://localhost:<port>`.
    var origin: String { "https://localhost:\(port)" }

    convenience init(handler: @escaping @Sendable (HTTPRequest) -> HTTPResponse) throws {
        try self.init(relayed: nil, limits: .none) { request, _ in handler(request) }
    }

    /// - Parameters:
    ///   - relayed: Where a relay tunnel announces its connections; nil for a listener that reads no PROXY header.
    ///   - limits: The handshake and idle limits of the listener.
    ///   - refuse: Judges a request head, with the report of its connection.
    ///   - respond: Answers a request, given the client address the listener names.
    init(relayed: RelayedPeers?, limits: NetworkHTTPServer.ConnectionLimits,
         refuse: @escaping @Sendable (HTTPRequest, HTTPAuthenticationReport) -> HTTPResponse? = { _, _ in nil },
         upgrade: @escaping @Sendable (HTTPRequest, HTTPAuthenticationReport) -> HTTPUpgrade? = { _, _ in nil },
         respond: @escaping @Sendable (HTTPRequest, PeerAddress) -> HTTPResponse) throws {
        certificates = try TLSTestCertificates()
        try certificates.makeChain()
        anchor = try XCTUnwrap(TLSIdentityLoader.parseCertificates(certificates.text("root.pem")).first)
        let identity = try TLSIdentityLoader.load(certificatePath: certificates.path("fullchain.pem"),
                                                  keyPath: certificates.path("leaf.key"))
        let listener = NetworkHTTPServer(mode: .publicTLS(port: 0, identity: identity, relayed: relayed),
                                         limits: limits) { _ in }
        let box = RequestLog()
        try listener.start(responder: HTTPResponder(
            refuse: refuse,
            respond: { request, channel in
                box.append(request)
                return .whole(respond(request, channel.peer))
            },
            upgrade: upgrade))
        port = try XCTUnwrap(listener.boundPort)
        server = listener
        log = box
    }

    /// Every request received so far.
    var requests: [HTTPRequest] { log.all }

    func stop() {
        server.stop()
        certificates.remove()
    }

    /// Requests seen, written from the listener's queue.
    private final class RequestLog: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [HTTPRequest] = []
        func append(_ request: HTTPRequest) { lock.withLock { requests.append(request) } }
        var all: [HTTPRequest] { lock.withLock { requests } }
    }
}
