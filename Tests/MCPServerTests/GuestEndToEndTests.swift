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
// ABOUTME: A guest watches over TLS, through the real public listener and the tunnel's own local connection, until the owner ends it.
// ABOUTME: Only the relay itself is played by the test: it passes bytes on and can stop reading, as a slow guest makes it do.

import Network
import XCTest
import HelperLib
@testable import mirroir_mcp

/// The relay and the tunnel's end of it: each connection a client makes is
/// opened to serve by `LoopbackLocalTarget`, as the tunnel opens it.
private final class RelayStandIn: @unchecked Sendable {
    // @unchecked Sendable: every mutable property is used on `queue`, or guarded by `lock`.

    static let client: [UInt8] = [203, 0, 113, 9]
    private static let chunk = 16_384

    private let queue = DispatchQueue(label: "test.relay")
    private let lock = NSLock()
    private var listener: NWListener?
    private var target: LoopbackLocalTarget?
    private var open: [(client: NWConnection, local: any LocalTargetConnection)] = []
    private var stalled = false
    private var stored: [LocalTargetEvent] = []

    /// What the tunnel was told, bytes left out.
    var events: [LocalTargetEvent] { lock.withLock { stored } }
    /// Take nothing more from serve.
    func stall() { lock.withLock { stalled = true } }

    func start() throws -> UInt16 {
        let listener = try ListenerMode.loopback(port: 0).start(
            queue: queue, newConnection: { [weak self] in self?.accept($0) }, onFailure: { _ in })
        self.listener = listener
        return try XCTUnwrap(listener.port?.rawValue)
    }

    func forward(to port: UInt16, relayed: RelayedPeers) {
        queue.sync { target = LoopbackLocalTarget(port: port, relayed: relayed) }
    }

    func stop() {
        queue.sync {
            if let listener { ListenerMode.stop(listener) }
            open.forEach { $0.client.cancel(); $0.local.close(graceful: false) }
            open = []
        }
    }

    private func accept(_ client: NWConnection) {
        guard let target else { return client.cancel() }
        client.start(queue: queue)
        let header = ProxyProtocolV2.header(for: RelayTunnelFrame.Open(
            family: .ipv4, sourceAddress: Self.client, destinationAddress: [127, 0, 0, 1], sourcePort: 50_000,
            destinationPort: 443, sni: "localhost"))
        let box = LocalBox()
        let local = target.connect(preface: header) { [weak self, weak client] event in
            self?.queue.async { if let client { self?.local(event, box, client) } }
        }
        box.connection = local
        open.append((client, local))
    }

    private final class LocalBox: @unchecked Sendable { var connection: (any LocalTargetConnection)? }

    private func local(_ event: LocalTargetEvent, _ box: LocalBox, _ client: NWConnection) {
        if case .bytes(let bytes) = event {
            client.send(content: Data(bytes), completion: .contentProcessed { _ in })
        } else {
            lock.withLock { stored.append(event) }
        }
        switch event {
        case .connected:
            // As the tunnel does: nothing is written before serve's side is up, so the header comes first.
            guard let connection = box.connection else { return }
            fromClient(client, connection)
            connection.read(max: Self.chunk)
        case .bytes: if !lock.withLock({ stalled }) { box.connection?.read(max: Self.chunk) }
        case .end: client.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
        case .failed, .connectFailed, .aborted: client.forceCancel()
        case .wrote, .authenticated: break
        }
    }

    private func fromClient(_ client: NWConnection, _ local: any LocalTargetConnection) {
        client.receive(minimumIncompleteLength: 1, maximumLength: Self.chunk) { [weak self] data, _, isComplete, error in
            if let data, !data.isEmpty { local.write(Array(data)) }
            if isComplete || error != nil { local.close(graceful: true) } else { self?.fromClient(client, local) }
        }
    }
}

final class GuestEndToEndTests: XCTestCase {

    private var certificates: TLSTestCertificates!
    private var directory = ""
    private var relay: RelayStandIn!
    private var serve: PublicServe!
    private var engine: SharingEngine!
    private var session: URLSession!
    private var hub: ViewerHub!
    private let stream = FedFrameStream()
    private var host = ""
    private var origin: String { "https://" + host }

    override func setUpWithError() throws {
        certificates = try TLSTestCertificates()
        try certificates.makeChain()
        directory = try ApprovalSocketDirectory.make()
        relay = RelayStandIn()
        // Guests reach the relay's port; serve listens on another.
        host = "localhost:\(try relay.start())"
        let relayed = RelayedPeers()
        let prepared = try PublicServe.prepare(
            PublicServe.Options(publicURL: try PublicURL("https://" + host), port: 0,
                                certificatePath: certificates.path("fullchain.pem"), keyPath: certificates.path("leaf.key")),
            oauthDirectory: directory, sharingDirectory: directory + "/s", viewer: false)
        engine = prepared.sharing
        hub = ViewerHub(stream: stream, bridge: LockedWindowBridge(), caller: RecordingToolCaller(), dragMode: .handback,
                            pasteboard: MemoryPasteboard(), makeEncoder: { ScriptedVideoEncoder(output: $0) })
        stream.publish(try ViewerFixtures.frame(sequence: 1))
        serve = try PublicServe.start(prepared, allowedOrigins: [], mcpReply: { _ in { _, _ in .whole(.text(200, "mcp")) } },
                                      viewerHub: nil, guestHub: hub, relayed: relayed, onFailure: { _ in })
        relay.forward(to: try XCTUnwrap(serve.boundPort), relayed: relayed)
        let root = try XCTUnwrap(TLSIdentityLoader.parseCertificates(certificates.text("root.pem")).first)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        session = URLSession(configuration: configuration, delegate: AnchoredSessionDelegate(anchor: root), delegateQueue: nil)
    }

    override func tearDown() {
        session?.invalidateAndCancel()
        relay?.stop()
        serve?.stop()
        certificates?.remove()
        try? FileManager.default.removeItem(atPath: directory)
    }

    // MARK: - A guest

    private func letIn(_ name: String, lasting seconds: Int = 3_600) throws -> (id: ShareID, cookie: String) {
        let made = try engine.share(with: name, lasting: seconds)
        _ = engine.ask(link: made.token, browser: name, label: "Firefox", address: "192.0.2.1")
        let window = engine.desk.open(made.share.id)
        let code = try XCTUnwrap(engine.desk.shown(in: window)).code
        guard case .letIn(let cookie) = engine.submit(browser: name, typed: code, label: "", address: "") else {
            throw ApprovalSocketError.malformed
        }
        return (made.share.id, SharingCookies.guest.name + "=" + cookie)
    }

    private func request(_ path: String, _ cookie: String?, _ headers: [String: String]) throws -> URLRequest {
        var request = URLRequest(url: try XCTUnwrap(URL(string: origin + path)))
        request.timeoutInterval = 10
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        return request
    }

    private func open(_ cookie: String, from page: String? = nil) throws -> URLSessionWebSocketTask {
        var opening = try request(GuestPath.socket, cookie, ["Sec-WebSocket-Protocol": ViewerUpgradeCheck.protocolName])
        opening.setValue(page ?? origin, forHTTPHeaderField: "Origin")
        opening.url = URL(string: "wss://" + host + GuestPath.socket)
        let socket = session.webSocketTask(with: opening)
        socket.resume()
        return socket
    }

    /// Read until the first update of the picture, as the page does.
    private func watch(_ socket: URLSessionWebSocketTask) async throws {
        var received = 0
        func read(atLeast count: Int) async throws {
            while received < count {
                guard case .data(let data) = try await socket.receive() else { continue }
                received += data.count
            }
            received -= count
        }
        try await read(atLeast: 12)
        try await socket.send(.data(Data("RFB 003.008\n".utf8)))
        try await read(atLeast: 2)
        try await socket.send(.data(Data([RFBSecurityType.mirroirToken.rawValue])))
        try await read(atLeast: 4)
        try await socket.send(.data(Data([1])))
        try await read(atLeast: 24)
        try await socket.send(.data(Data(RFBClientMessage.setEncodings(
            [RFBEncoding.openH264, RFBEncoding.mirroirStatus]).serialized())))
        try await socket.send(.data(Data(RFBClientMessage.framebufferUpdateRequest(
            incremental: false, rect: RFBRect(x: 0, y: 0, width: 64, height: 128)).serialized())))
        received = 0
        try await read(atLeast: 1)
    }

    private func state(_ cookie: String) async throws -> String? {
        let (data, _) = try await session.data(for: try request(GuestPath.state, cookie, ["Sec-Fetch-Site": "same-origin"]))
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["state"] as? String
    }

    private func isWatching(_ id: ShareID) -> Bool {
        guard case .watching? = engine.list().shares.first(where: { $0.id == id })?.state else { return false }
        return true
    }

    // MARK: - Tests

    func testAGuestWatchesThroughTheRelayUntilTheOwnerEndsIt() async throws {
        let priya = try letIn("Priya")
        let before = try await state(priya.cookie)
        XCTAssertEqual(before, "live")
        let socket = try open(priya.cookie)
        try await watch(socket)
        XCTAssertTrue(isWatching(priya.id))
        XCTAssertTrue(relay.events.contains(.authenticated), "the relay keeps a guest's connection")

        let began = Date()
        guard case .ended(let result) = try ShareSocketClient(directory: directory + "/s").perform(.end(priya.id)) else {
            return XCTFail("it ended")
        }
        XCTAssertEqual(result.outcome, .ended)
        do {
            while true { _ = try await socket.receive() }
        } catch {
            XCTAssertLessThan(Date().timeIntervalSince(began), 2)
        }
        let after = try await state(priya.cookie)
        XCTAssertEqual(after, "ended")
    }

    /// The relay holds what a slow guest has not read. Ending the stream would
    /// let it be delivered; only a failure makes the tunnel reset it.
    func testEndResetsTheStreamOfAGuestWhoDoesNotRead() async throws {
        let priya = try letIn("Priya")
        let socket = try open(priya.cookie)
        try await watch(socket)
        relay.stall()
        for sequence in 2..<40 { stream.publish(try ViewerFixtures.frame(sequence: UInt64(sequence))) }
        XCTAssertFalse(relay.events.contains(.aborted))
        _ = engine.end(priya.id, from: .page)
        XCTAssertTrue(waitUntil(timeout: 1) { relay.events.contains(.aborted) }, "\(relay.events)")
        XCTAssertFalse(relay.events.contains(.end))
        socket.cancel()
    }

    func testAShareThatReachesItsTimeResetsTheStreamOfAGuestWhoDoesNotRead() async throws {
        let priya = try letIn("Priya", lasting: 3)
        let socket = try open(priya.cookie)
        try await watch(socket)
        relay.stall()
        for sequence in 2..<40 { stream.publish(try ViewerFixtures.frame(sequence: UInt64(sequence))) }
        XCTAssertFalse(relay.events.contains(.aborted))
        XCTAssertTrue(waitUntil(timeout: 6) { relay.events.contains(.aborted) }, "\(relay.events)")
        XCTAssertFalse(relay.events.contains(.end), "what waits is never delivered after the end")
        XCTAssertNil(engine.registry.share(priya.id))
        socket.cancel()
    }

    /// The socket of the browser that was replaced passed its check before the other was let in, and attaches after.
    func testAReplacedBrowserThatAttachesLateNeitherWatchesNorTakesThePlace() async throws {
        let old = try letIn("Priya")
        guard case .guest(let first, _, _) = engine.visitor(presenting: String(old.cookie.split(separator: "=", maxSplits: 1)[1])) else {
            return XCTFail("the first browser is in")
        }
        let late = engine.watcher(for: first, from: nil, page: nil)
        let link = try engine.newLink(for: old.id)
        _ = engine.ask(link: link.token, browser: "second", label: "Safari", address: "192.0.2.2")
        let window = engine.desk.open(old.id)
        let code = try XCTUnwrap(engine.desk.shown(in: window)).code
        guard case .letIn(let cookie) = engine.submit(browser: "second", typed: code, label: "", address: "") else {
            return XCTFail("the code is right")
        }
        let socket = try open(SharingCookies.guest.name + "=" + cookie)
        try await watch(socket)
        let guests = hub.guests
        XCTAssertEqual(guests.count, 1)

        let transport = InMemoryTransport()
        try RFBClientSession(hub: hub, transport: transport, auth: .preAuthenticatedToken, kind: "web", throttle: nil,
                             principal: .guest(late)).start()
        XCTAssertTrue(transport.waitStarted())
        transport.deliver(Array("RFB 003.008\n".utf8))
        XCTAssertTrue(waitUntil(timeout: 2) { transport.isClosed })
        XCTAssertEqual(hub.guests, guests, "the second browser goes on watching")
        XCTAssertTrue(isWatching(old.id))
        socket.cancel()
    }

    func testAPageThatDoesNotReadIsResetWhenAnotherTakesItsPlace() async throws {
        let priya = try letIn("Priya")
        let first = try open(priya.cookie)
        try await watch(first)
        relay.stall()
        for sequence in 2..<40 { stream.publish(try ViewerFixtures.frame(sequence: UInt64(sequence))) }
        let guest = try XCTUnwrap(hub.guests.first)
        let second = ViewerPrincipal.guest(engine.watcher(for: guest, from: nil, page: nil))
        let transport = InMemoryTransport()
        try RFBClientSession(hub: hub, transport: transport, auth: .preAuthenticatedToken, kind: "web", throttle: nil,
                             principal: second).start()
        XCTAssertTrue(transport.waitStarted())
        _ = try RFBTranscript(transport: transport).handshakeToken()
        XCTAssertTrue(waitUntil(timeout: 1) { relay.events.contains(.aborted) }, "\(relay.events)")
        XCTAssertFalse(relay.events.contains(.end))
        first.cancel()
    }

    func testAPageThatIsToldToCloseAndDoesNotReadIsResetSoonAfter() async throws {
        let socket = try open(try letIn("Priya").cookie)
        try await watch(socket)
        relay.stall()
        for sequence in 2..<40 { stream.publish(try ViewerFixtures.frame(sequence: UInt64(sequence))) }
        // A text message is not RFB: serve sends a close frame, behind what this page never takes.
        try await socket.send(.string("x"))
        XCTAssertTrue(waitUntil(timeout: TimingConstants.viewerCloseGraceSeconds + 2) { relay.events.contains(.aborted) },
                      "\(relay.events)")
        XCTAssertFalse(relay.events.contains(.end))
        socket.cancel()
    }

    func testASocketFromAnotherMacsPageOpensNothingOverTheWire() async throws {
        let priya = try letIn("Priya")
        let mine = try open(priya.cookie)
        try await watch(mine)
        let forged = try open(priya.cookie, from: "https://other.example.com")
        do {
            _ = try await forged.receive()
            XCTFail("the page of another Mac was let in")
        } catch {
            XCTAssertEqual((forged.response as? HTTPURLResponse)?.statusCode, 403)
        }
        XCTAssertEqual(mine.closeCode, .invalid, "the guest's own page still watches")
        XCTAssertTrue(isWatching(priya.id))
    }

    func testTheClientsAddressIsTheOneTheRelayStates() async throws {
        let priya = try letIn("Priya")
        let socket = try open(priya.cookie)
        try await watch(socket)
        XCTAssertEqual(engine.list().shares.first?.figures.address, "203.0.113.9")
        socket.cancel()
    }
}
