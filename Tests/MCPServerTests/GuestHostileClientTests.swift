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
// ABOUTME: What a guest whose browser is not ours can do: send without end, read nothing, or leave at the worst moment.
// ABOUTME: An end must hold at once, nothing may pile up, and nobody else may pay for it.

import HelperLib
import Network
import XCTest
@testable import mirroir_mcp

final class GuestHostileClientTests: XCTestCase {

    /// Counts what a handler was given, and holds it there until told to go on.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes = 0
        private var calls = 0
        private let opened = DispatchSemaphore(value: 0)
        var taken: Int { lock.withLock { bytes } }
        var entered: Int { lock.withLock { calls } }
        func hold(_ received: [UInt8]) {
            lock.withLock {
                bytes += received.count
                calls += 1
            }
            opened.wait()
        }
        func open() { opened.signal() }
    }

    /// Written before `accepted` is fulfilled and read after it.
    private final class Box: @unchecked Sendable { var transport: NetworkViewerTransport? }

    private let stream = FedFrameStream()
    private let guest = GuestIdentity(share: ShareID(), admission: UUID())
    private lazy var hub = ViewerHub(stream: stream, bridge: LockedWindowBridge(), caller: RecordingToolCaller(),
                                     dragMode: .handback, pasteboard: MemoryPasteboard(),
                                     pollInterval: .milliseconds(50))

    private func watcher() -> ViewerPrincipal {
        .guest(GuestWatcher(identity: guest, page: nil, mayWatch: { true }, budget: GuestRequestBudget(),
                             joined: { _, _ in }, left: { _ in }))
    }

    private func session(_ pipe: InMemoryTransport, _ principal: ViewerPrincipal) throws -> RFBClientSession {
        try RFBClientSession(hub: hub, transport: pipe, auth: .preAuthenticatedToken, kind: "guest",
                             throttle: nil, principal: principal)
    }

    private func request() -> [UInt8] {
        RFBClientMessage.framebufferUpdateRequest(
            incremental: true, rect: RFBRect(x: 0, y: 0, width: 64, height: 128)).serialized()
    }

    /// A session that is watching by pixels, as a guest's own client would.
    private func watching(_ principal: ViewerPrincipal) throws -> (session: RFBClientSession, pipe: InMemoryTransport) {
        stream.publish(try ViewerFixtures.frame(sequence: 1))
        let pipe = InMemoryTransport()
        let session = try session(pipe, principal)
        session.start()
        XCTAssertTrue(pipe.waitStarted())
        _ = try RFBTranscript(transport: pipe).handshakeToken()
        pipe.deliver(RFBClientMessage.setEncodings([RFBEncoding.hextile]).serialized() + request())
        XCTAssertFalse(pipe.unread.isEmpty, "the first picture")
        _ = try pipe.read(pipe.unread.count)
        return (session, pipe)
    }

    // MARK: - An end holds at once

    /// The session's queue is busy and a request waits on it. `end` must not wait behind them.
    private func checkEndsAtOnce(_ principal: ViewerPrincipal, isCut: Bool, _ end: (RFBClientSession) -> Void,
                                 line: UInt = #line) throws {
        let (session, pipe) = try watching(principal)
        let busy = DispatchSemaphore(value: 0)
        session.queue.async { busy.wait() }
        let sent = expectation(description: "the guest's request was taken")
        DispatchQueue.global().async { [self] in
            pipe.deliver(request())
            sent.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.1)
        let before = pipe.unread.count
        end(session)
        if isCut { XCTAssertTrue(pipe.wasCut, "before the queue gets to it", line: line) }
        stream.publish(try ViewerFixtures.frame(sequence: 2, shade: 200))
        busy.signal()
        wait(for: [sent], timeout: 5)
        XCTAssertTrue(waitUntil { pipe.isClosed }, line: line)
        XCTAssertEqual(pipe.unread.count, before, "no picture after the end", line: line)
    }

    func testAnEndDoesNotWaitBehindWhatTheGuestSent() throws {
        try checkEndsAtOnce(watcher(), isCut: true) { [hub] _ in hub.cutGuests(of: nil) }
        try checkEndsAtOnce(watcher(), isCut: true) { $0.letInNoMore() }
        try checkEndsAtOnce(watcher(), isCut: true) { $0.replacedByAnother() }
        try checkEndsAtOnce(.owner, isCut: false) { $0.authorityEnded() }
    }

    func testBytesAreTakenOnlyAsFastAsTheyAreHandled() throws {
        let (session, pipe) = try watching(watcher())
        let busy = DispatchSemaphore(value: 0)
        session.queue.async { busy.wait() }
        let handled = expectation(description: "handled")
        handled.isInverted = true
        let later = expectation(description: "handled once the session is free")
        DispatchQueue.global().async { [self] in
            pipe.deliver(request())
            handled.fulfill()
            later.fulfill()
        }
        wait(for: [handled], timeout: 0.3)
        busy.signal()
        wait(for: [later], timeout: 5)
    }

    func testAClientThatSendsWithoutEndBeforeTheHandshakeIsClosed() throws {
        let pipe = InMemoryTransport()
        try session(pipe, watcher()).start()
        XCTAssertTrue(pipe.waitStarted())
        _ = try pipe.read(RFBProtocolVersion.wireLength)
        // No window is shown yet, so the last byte of the handshake waits, and what follows with it.
        pipe.deliver(Array("RFB 003.008\n".utf8) + [RFBSecurityType.mirroirToken.rawValue, 1])
        for _ in 0..<60 { pipe.deliver([UInt8](repeating: 0, count: 1_024)) }
        XCTAssertFalse(pipe.isClosed)
        for _ in 0..<10 { pipe.deliver([UInt8](repeating: 0, count: 1_024)) }
        XCTAssertTrue(waitUntil { pipe.isClosed })
    }

    // MARK: - The stream

    func testAPageReplacedAndClosedWhileTheFirstStartsTheStreamStopsNothing() throws {
        let (first, second) = (InMemoryTransport(), InMemoryTransport())
        let (one, other) = (try session(first, watcher()), try session(second, watcher()))
        stream.duringSubscribe = { [hub] in
            XCTAssertTrue(hub.attach(other))
            hub.detach(other)
        }
        XCTAssertTrue(hub.attach(one))
        XCTAssertEqual(stream.subscriberCount, 0)
        let later = InMemoryTransport()
        XCTAssertTrue(hub.attach(try session(later, watcher())), "and the next one starts it again")
        XCTAssertEqual(stream.subscriberCount, 1)
    }

    // MARK: - The connection

    /// A client on a real connection to a transport that hands its bytes to `receive`.
    private func connect(_ framing: NetworkViewerTransport.Framing, listenerQueue: DispatchQueue,
                         receive: @escaping @Sendable ([UInt8]) -> Void,
                         closed: @escaping @Sendable () -> Void) throws -> (NWConnection, NetworkViewerTransport) {
        let listener = try NWListener(using: .tcp, on: .any)
        defer { listener.cancel() }
        let accepted = expectation(description: "accepted")
        let box = Box()
        let ready = expectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.newConnectionHandler = { connection in
            let transport = NetworkViewerTransport(connection: connection, framing: framing, queue: listenerQueue)
            box.transport = transport
            transport.start(receive: receive, closed: closed)
            accepted.fulfill()
        }
        listener.start(queue: listenerQueue)
        wait(for: [ready], timeout: 5)
        let client = NWConnection(host: "127.0.0.1", port: try XCTUnwrap(listener.port), using: .tcp)
        client.start(queue: DispatchQueue(label: "test.hostile.client"))
        wait(for: [accepted], timeout: 5)
        return (client, try XCTUnwrap(box.transport))
    }

    func testABusyGuestHoldsUpNeitherTheListenerNorItsOwnEnd() throws {
        let gate = Gate()
        let listenerQueue = DispatchQueue(label: "test.hostile.listener")
        let closed = expectation(description: "closed")
        let (client, transport) = try connect(.raw, listenerQueue: listenerQueue, receive: { gate.hold($0) },
                                              closed: { closed.fulfill() })
        defer {
            gate.open()
            client.cancel()
        }
        for _ in 0..<64 {
            client.send(content: Data(count: 64 * 1024), completion: .contentProcessed { _ in })
        }
        XCTAssertTrue(waitUntil { gate.entered == 1 })
        let free = expectation(description: "the listener's queue is free")
        listenerQueue.async { free.fulfill() }
        wait(for: [free], timeout: 2)
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(gate.entered, 1, "nothing more is read while the first bytes are handled")
        XCTAssertLessThanOrEqual(gate.taken, 64 * 1024)
        transport.cut()
        wait(for: [closed], timeout: 2)
    }

    func testATransportCutBeforeItStartedReadsNothing() {
        let connection = NWConnection(host: "127.0.0.1", port: 9, using: .tcp)
        let transport = NetworkViewerTransport(connection: connection, framing: .raw, queue: DispatchQueue(label: "test"))
        transport.cut()
        weak var kept: Gate?
        do {
            let gate = Gate()
            kept = gate
            transport.start(receive: { gate.hold($0) }, closed: { gate.open() })
        }
        XCTAssertNil(kept, "the handlers, and the session they hold, are let go")
    }

    // MARK: - WebSocket

    func testPingsGetOnePongAtATimeAndTheLatestIsAnswered() {
        var pongs = WebSocketPongs()
        XCTAssertEqual(pongs.pinged([1]), [1])
        for ping in 2...200 { XCTAssertNil(pongs.pinged([UInt8(ping)])) }
        XCTAssertEqual(pongs.left(), [200])
        XCTAssertNil(pongs.pinged([7]))
        XCTAssertEqual(pongs.left(), [7])
        XCTAssertNil(pongs.left())
        XCTAssertEqual(pongs.pinged([8]), [8])
    }

    private func clientFrame(_ opcode: UInt8, _ payload: [UInt8], fin: Bool) -> [UInt8] {
        [(fin ? 0x80 : 0) | opcode, 0x80 | UInt8(payload.count), 0, 0, 0, 0] + payload
    }

    func testAMessageInEndlessPiecesIsRefused() {
        var empty = WebSocketFrameParser()
        empty.append(clientFrame(WebSocketFraming.Opcode.binary, [1], fin: false)
                     + clientFrame(WebSocketFraming.Opcode.continuation, [], fin: false))
        XCTAssertThrowsError(try empty.next()) { XCTAssertEqual($0 as? WebSocketError, .badFragmentation) }

        var endless = WebSocketFrameParser()
        endless.append(clientFrame(WebSocketFraming.Opcode.binary, [1], fin: false))
        for _ in 1..<WebSocketFrameParser.maxFragments {
            endless.append(clientFrame(WebSocketFraming.Opcode.continuation, [1], fin: false))
        }
        XCTAssertNil(try endless.next())
        endless.append(clientFrame(WebSocketFraming.Opcode.continuation, [1], fin: false))
        XCTAssertThrowsError(try endless.next()) { XCTAssertEqual($0 as? WebSocketError, .badFragmentation) }

        var ended = WebSocketFrameParser()
        ended.append(clientFrame(WebSocketFraming.Opcode.binary, [1], fin: false)
                     + clientFrame(WebSocketFraming.Opcode.continuation, [], fin: true))
        XCTAssertEqual(try ended.next(), .binary([1]), "an empty last piece is how some clients end a message")
    }
}
