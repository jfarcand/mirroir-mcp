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
// ABOUTME: The tunnel part of ApprovalNeverOverANetworkTests: every public path, through a real relay tunnel, with the
// ABOUTME: code and the handle, approves nothing unless the request's own browser posts the code to its page.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

extension ApprovalNeverOverANetworkTests {

    func testNoRequestThroughTheTunnelApprovesWithoutTheBrowsersCookie() throws {
        // The public listener's own responder, behind a real tunnel: what the relay sends on a
        // stream arrives here as a connection. TLS is left out; the tunnel carries bytes either way.
        let listener = NetworkHTTPServer(mode: .loopback(port: 0)) { _ in }
        try listener.start(responder: PublicListenerRouter.responder(try publicRoutes()))
        defer { listener.stop() }
        let key = InMemoryDeviceKey()
        let handshaker = RelayLoopbackTunnelTests.Handshaker(enrolled: key)
        let relayServer = try RelayLoopbackServer { connection in
            connection.onFrame = { frame, connection in handshaker.handle(frame, connection) }
        }
        defer { relayServer.stop() }
        let statuses = Collected<RelayTunnelClient.Status>()
        let setup = RelayTunnelSetup(
            endpoint: try RelayEndpoint(relayServer.url), key: key,
            dependencies: .init(dialer: try RelayWebSocketDialer(trustedCAFile: relayServer.rootFile),
                                localTarget: LoopbackLocalTarget(port: try XCTUnwrap(listener.boundPort)),
                                scheduler: RelaySystemScheduler()),
            proxyHeader: false, random: { $0.upperBound })
        let client = RelayTunnelClient(setup: setup) { statuses.add($0) }
        client.start()
        defer { client.stop() }
        XCTAssertTrue(waitUntil(timeout: 15) { statuses.values.contains(.ready(handshaker.limits)) }, "READY")
        let relay = try XCTUnwrap(relayServer.connections.first)

        var stream: UInt32 = 0
        var answered = Set<String>()
        for path in Self.publicPaths + Self.noSuchPaths {
            let form = OAuthTestServer.form(members)
            let requests = [
                "GET \(path)?\(form) HTTP/1.1\r\nHost: \(Self.publicHost)\r\nAuthorization: Bearer \(accessToken)\r\n"
                    + "X-Approval-Code: \(code)\r\nCookie: \(Self.browserCookie); code=\(code); request=\(handle)\r\n\r\n",
                "POST \(path)?\(form) HTTP/1.1\r\nHost: \(Self.publicHost)\r\nOrigin: \(OAuthTestServer.issuer)\r\n"
                    + "Content-Type: \(OAuthHTTP.formMediaType)\r\nContent-Length: \(form.utf8.count)\r\n\r\n\(form)",
                "POST \(path)/\(code)?\(form) HTTP/1.1\r\nHost: \(Self.publicHost)\r\n"
                    + "Content-Type: \(OAuthHTTP.formMediaType)\r\nContent-Length: \(form.utf8.count)\r\n\r\n\(form)",
            ]
            for request in requests {
                stream += 1
                let id = stream
                relay.send(.open(streamID: id, TunnelHarness.open()))
                relay.send(.data(streamID: id, Array(request.utf8)))
                func reply() -> String {
                    String(decoding: relay.frames.flatMap { frame -> [UInt8] in
                        if case .data(id, let bytes) = frame { return bytes }
                        return []
                    }, as: UTF8.self)
                }
                XCTAssertTrue(waitUntil(timeout: 15) { reply().contains("\r\n\r\n") }, "no answer to \(path)")
                answered.insert(String(reply().prefix(12)))
                let head = reply().components(separatedBy: "\r\n\r\n")[0]
                for header in head.components(separatedBy: "\r\n") where header.lowercased().hasPrefix("location:") {
                    let location = header.dropFirst("location:".count).trimmingCharacters(in: .whitespaces)
                    XCTAssertFalse(Self.givesTheApplicationSomething(location),
                                   "\(path) was answered through the tunnel with a redirect to the application")
                }
                relay.send(.close(streamID: id))
            }
        }
        XCTAssertEqual(Int(stream), 3 * (Self.publicPaths.count + Self.noSuchPaths.count))
        XCTAssertTrue(answered.contains("HTTP/1.1 200"), "requests reached the listener through the tunnel: \(answered)")
        XCTAssertTrue(answered.contains("HTTP/1.1 404"), "the page's form without the cookie found nothing: \(answered)")
        assertNothingWasApproved()
    }
}
