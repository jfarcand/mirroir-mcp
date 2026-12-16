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
// ABOUTME: Pass-through, whole: an HTTPS client reaches serve's TLS listener through an in-test relay and the tunnel, on loopback.
// ABOUTME: The in-test relay only copies bytes between its client socket and a stream, and the test checks it never saw plaintext.

import Network
import XCTest
@testable import mirroir_mcp

final class RelayPassThroughTests: XCTestCase {

    func testAnHTTPSClientReachesServesTLSListenerThroughTheTunnel() throws {
        // Serve's public listener: the production HTTPS server, with a certificate for the name the client asks for.
        let marker = "plaintext-only-the-mac-and-the-client-see"
        // It reads the tunnel's PROXY header, so it names each client by the address the relay saw.
        let relayed = RelayedPeers()
        let seenPeers = Collected<String>()
        // A request for /second stands for one whose access token the listener admitted.
        let serve = try HTTPSTestStub(relayed: relayed, limits: .none, refuse: { request, report in
            if request.path == "/second" { report.authenticated() }
            return nil
        }) { request, peer in
            seenPeers.add(peer.host)
            return .text(200, "\(marker) \(request.path)")
        }
        defer { serve.stop() }

        let key = InMemoryDeviceKey()
        let control = InTestRelayControlSide(enrolled: key)
        let clientSide = try InTestRelayClientSide()
        defer { clientSide.stop() }
        let relay = try RelayLoopbackServer { connection in
            clientSide.attach(connection)
            connection.onFrame = { frame, connection in
                if !control.handle(frame, connection) { clientSide.handle(frame) }
            }
        }
        defer { relay.stop() }

        let setup = RelayTunnelSetup(
            endpoint: try RelayEndpoint(relay.url), key: key,
            dependencies: .init(dialer: try RelayWebSocketDialer(trustedCAFile: relay.rootFile),
                                localTarget: LoopbackLocalTarget(port: serve.port, relayed: relayed),
                                scheduler: RelaySystemScheduler()),
            proxyHeader: true, random: { $0.upperBound })
        let tunnel = RelayTunnelClient(setup: setup) { _ in }
        tunnel.start()
        defer { tunnel.stop() }
        let deadline = Date().addingTimeInterval(15)
        while !control.isReady, Date() < deadline { usleep(10_000) }
        XCTAssertTrue(control.isReady, "the tunnel did not come up")

        // The client validates serve's certificate, end to end, through bytes the relay only copies.
        let session = URLSession(configuration: .ephemeral, delegate: AnchoredSessionDelegate(anchor: serve.anchor),
                                 delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        for path in ["/first", "/second"] {
            let url = try XCTUnwrap(URL(string: "https://localhost:\(clientSide.port)\(path)"))
            let answered = expectation(description: "answered \(path)")
            let outcome = Collected<(Int?, String, String?)>()
            session.dataTask(with: url) { data, response, error in
                outcome.add(((response as? HTTPURLResponse)?.statusCode,
                             String(decoding: data ?? Data(), as: UTF8.self), error?.localizedDescription))
                answered.fulfill()
            }.resume()
            wait(for: [answered], timeout: 20)
            let result = try XCTUnwrap(outcome.values.first)
            XCTAssertNil(result.2)
            XCTAssertEqual(result.0, 200)
            XCTAssertEqual(result.1.trimmingCharacters(in: .newlines), "\(marker) \(path)")
        }
        XCTAssertEqual(serve.requests.map(\.path), ["/first", "/second"])
        // The relay hears once, for the stream of the authenticated request only.
        let told = Date().addingTimeInterval(5)
        while clientSide.authenticated.isEmpty, Date() < told { usleep(10_000) }
        XCTAssertEqual(clientSide.authenticated.count, 1)
        XCTAssertNotEqual(clientSide.authenticated.first, 1, "the first stream carried no authenticated request")
        // The client came from loopback; serve names it by the address in the relay's OPEN.
        XCTAssertEqual(Set(seenPeers.values), ["203.0.113.7"])

        // All the relay copied is TLS: a handshake record first, and never the plaintext.
        let copied = clientSide.copied
        XCTAssertEqual(copied.fromClients.first, 0x16, "the first byte of a stream is a TLS handshake record")
        XCTAssertEqual(copied.toClients.first, 0x16)
        XCTAssertGreaterThan(copied.toClients.count, marker.utf8.count)
        for bytes in [copied.fromClients, copied.toClients] {
            XCTAssertNil(Data(bytes).range(of: Data(marker.utf8)), "the relay saw plaintext")
            XCTAssertNil(Data(bytes).range(of: Data("GET /first".utf8)), "the relay saw the request")
        }
    }
}
