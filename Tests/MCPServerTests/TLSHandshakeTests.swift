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
// ABOUTME: A real TLS handshake on a Network.framework listener serving an in-memory identity built from PEM files,
// ABOUTME: answered to URLSession over HTTP/1.1; the client trusts only the test root, so the chain must be sent.

import Network
import XCTest
@testable import mirroir_mcp

final class TLSHandshakeTests: XCTestCase {

    private var certificates: TLSTestCertificates?
    private var listener: NWListener?

    override func tearDown() {
        ListenerMode.stop(listener)
        listener = nil
        certificates?.remove()
        certificates = nil
    }

    /// Start a TLS listener on loopback that answers every request with its
    /// request line, then closes. Returns the port.
    private func startServer(identity: TLSIdentity) throws -> UInt16 {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity.identity)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        parameters.requiredLocalEndpoint = LoopbackListener.localEndpoint(port: 0)
        let server = try NWListener(using: parameters)
        listener = server

        let ready = expectation(description: "listening")
        server.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        server.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, _, _ in
                let head = String(decoding: data ?? Data(), as: UTF8.self)
                let requestLine = head.components(separatedBy: "\r\n").first ?? ""
                let response = HTTPResponse.text(200, requestLine).serialized()
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        server.start(queue: .global())
        wait(for: [ready], timeout: 5)
        return try XCTUnwrap(server.port?.rawValue)
    }

    /// GET `path` over https, trusting only `anchor`.
    private func get(port: UInt16, path: String, anchor: SecCertificate) throws -> (status: Int?, body: String, error: Error?) {
        let delegate = AnchoredSessionDelegate(anchor: anchor)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let url = try XCTUnwrap(URL(string: "https://localhost:\(port)\(path)"))
        let done = expectation(description: "answered")
        var result: (Int?, String, Error?) = (nil, "", nil)
        session.dataTask(with: url) { data, response, error in
            result = ((response as? HTTPURLResponse)?.statusCode, String(decoding: data ?? Data(), as: UTF8.self), error)
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 15)
        return result
    }

    private func rootCertificate(_ files: TLSTestCertificates) throws -> SecCertificate {
        try XCTUnwrap(TLSIdentityLoader.parseCertificates(files.text("root.pem")).first)
    }

    func testAnInMemoryIdentityCompletesAHandshakeAndServesARequest() throws {
        let files = try TLSTestCertificates()
        certificates = files
        try files.makeChain()
        let identity = try TLSIdentityLoader.load(certificatePath: files.path("fullchain.pem"),
                                                  keyPath: files.path("leaf.key"))
        let port = try startServer(identity: identity)

        let answer = try get(port: port, path: "/mcp?probe=1", anchor: try rootCertificate(files))
        XCTAssertNil(answer.error)
        XCTAssertEqual(answer.status, 200)
        XCTAssertEqual(answer.body, "GET /mcp?probe=1 HTTP/1.1\n")
    }

    func testWithoutItsIntermediateTheChainDoesNotVerify() throws {
        let files = try TLSTestCertificates()
        certificates = files
        try files.makeChain()
        let leafOnly = try TLSIdentityLoader.identity(certificatePEM: files.text("leaf.pem"),
                                                      keyPEM: files.text("leaf.key"))
        let port = try startServer(identity: leafOnly)

        let answer = try get(port: port, path: "/", anchor: try rootCertificate(files))
        XCTAssertNotNil(answer.error, "the client cannot reach the root without the intermediate")
        XCTAssertNil(answer.status)
    }
}
