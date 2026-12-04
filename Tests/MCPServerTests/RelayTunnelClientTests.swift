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
// ABOUTME: The relay tunnel's driver against fake boundaries: reconnect after GOAWAY, the backoff schedule on an injected clock, enrolment.
// ABOUTME: The test plays the relay frame by frame through the codec; nothing here opens a socket or waits for real time.

import XCTest
@testable import mirroir_mcp

final class RelayTunnelClientTests: XCTestCase {

    private let dialer = FakeRelayDialer()
    private let localTarget = FakeLocalTarget()
    private let key = InMemoryDeviceKey()
    private var relay = TestRelay()

    private func setup(scheduler: ManualScheduler,
                       random: @escaping @Sendable (ClosedRange<TimeInterval>) -> TimeInterval = { $0.upperBound })
        throws -> RelayTunnelSetup {
        RelayTunnelSetup(endpoint: try RelayEndpoint("https://\(TestRelay.hostname)"), key: key,
                         dependencies: .init(dialer: dialer, localTarget: localTarget, scheduler: scheduler),
                         proxyHeader: false, random: random)
    }

    /// Let the client's queue run everything queued so far, several hops deep.
    private func settle(_ client: RelayTunnelClient) {
        for _ in 0..<6 {
            let done = DispatchSemaphore(value: 0)
            client.afterPending { done.signal() }
            XCTAssertEqual(done.wait(timeout: .now() + 5), .success, "the client's queue is stuck")
        }
    }

    /// Play the relay's side of the handshake on `transport`.
    private func handshake(_ transport: FakeRelayTransport, client: RelayTunnelClient) throws {
        transport.deliver(.opened)
        settle(client)
        guard case .hello(let hello)? = transport.sent.first else { return XCTFail("no HELLO: \(transport.sent)") }
        transport.deliver(relay.challenge)
        settle(client)
        guard case .auth(let auth)? = transport.sent.dropFirst().first else { return XCTFail("no AUTH") }
        transport.deliver(relay.answer(hello: hello, auth: auth))
        settle(client)
    }

    private func enrolKey() throws {
        relay.enrolled.insert(try XCTUnwrap(RelayTunnelSignature.thumbprint(publicKey: key.publicKey)))
    }

    func testGoawayThenReconnect() throws {
        try enrolKey()
        let scheduler = ManualScheduler()
        let statuses = Collected<RelayTunnelClient.Status>()
        let client = RelayTunnelClient(setup: try setup(scheduler: scheduler, random: { _ in 0.4 })) {
            statuses.add($0)
        }
        client.start()
        settle(client)
        XCTAssertEqual(dialer.transports.count, 1)
        try handshake(dialer.transports[0], client: client)
        XCTAssertEqual(statuses.values, [.connecting, .ready(relay.limits)])

        // A planned shutdown with no stream: the tunnel closes, and the next one is dialled within a second.
        dialer.transports[0].deliver(goaway(.noError))
        settle(client)
        XCTAssertTrue(dialer.transports[0].isClosed)
        XCTAssertEqual(statuses.values.last,
                       .waiting(delay: 0.4, after: .relayGoaway(code: RelayErrorCode.noError.rawValue)))
        XCTAssertEqual(dialer.transports.count, 1, "not before the delay")
        scheduler.fire(delay: 0.4)
        settle(client)
        XCTAssertEqual(dialer.transports.count, 2)
        try handshake(dialer.transports[1], client: client)
        XCTAssertEqual(statuses.values.last, .ready(relay.limits))
        XCTAssertEqual(dialer.transports[1].sent.first?.type, .hello)
    }

    func testFailedAttemptsFollowTheBackoffScheduleOnTheInjectedClock() throws {
        let scheduler = ManualScheduler()
        let statuses = Collected<RelayTunnelClient.Status>()
        let client = RelayTunnelClient(setup: try setup(scheduler: scheduler)) { statuses.add($0) }
        client.start()
        let expected: [TimeInterval] = [1, 2, 4, 8, 16, 32, 60, 60]
        for (attempt, delay) in expected.enumerated() {
            settle(client)
            XCTAssertEqual(dialer.transports.count, attempt + 1)
            dialer.transports[attempt].deliver(.ended(.connectFailed("refused")))
            settle(client)
            XCTAssertEqual(statuses.values.last,
                           .waiting(delay: delay, after: .transport(.connectFailed("refused"))))
            scheduler.fire(delay: delay)
        }
        settle(client)
        XCTAssertEqual(dialer.transports.count, expected.count + 1)
    }

    func testSixtySecondsInReadyResetTheBackoff() throws {
        try enrolKey()
        let scheduler = ManualScheduler()
        let statuses = Collected<RelayTunnelClient.Status>()
        let client = RelayTunnelClient(setup: try setup(scheduler: scheduler)) { statuses.add($0) }
        client.start()
        for delay in [1.0, 2.0] {
            settle(client)
            dialer.transports.last?.deliver(.ended(.lost))
            settle(client)
            scheduler.fire(delay: delay)
        }
        settle(client)
        try handshake(dialer.transports[2], client: client)
        scheduler.advance(60)
        dialer.transports[2].deliver(.ended(.lost))
        settle(client)
        XCTAssertEqual(statuses.values.last, .waiting(delay: 1, after: .transport(.lost)))
    }

    func testReplacedStopsTheClientForGood() throws {
        try enrolKey()
        let scheduler = ManualScheduler()
        let statuses = Collected<RelayTunnelClient.Status>()
        let client = RelayTunnelClient(setup: try setup(scheduler: scheduler)) { statuses.add($0) }
        client.start()
        settle(client)
        try handshake(dialer.transports[0], client: client)
        dialer.transports[0].deliver(goaway(.replaced))
        settle(client)
        XCTAssertEqual(statuses.values.last, .stopped(.replaced))
        XCTAssertEqual(scheduler.delays.filter { $0 != RelayTunnelConnection.closeFlushTimeout }, [],
                       "no reconnect is scheduled")
        XCTAssertEqual(dialer.transports.count, 1)
    }

    func testStopSendsGoawayAndClosesWithoutReconnecting() throws {
        try enrolKey()
        let scheduler = ManualScheduler()
        let statuses = Collected<RelayTunnelClient.Status>()
        let client = RelayTunnelClient(setup: try setup(scheduler: scheduler)) { statuses.add($0) }
        client.start()
        settle(client)
        try handshake(dialer.transports[0], client: client)
        client.stop()
        settle(client)
        XCTAssertEqual(dialer.transports[0].sent.last, goaway(.noError))
        XCTAssertTrue(dialer.transports[0].isClosed)
        XCTAssertEqual(statuses.values.last, .stopped(.shutdown))
        XCTAssertEqual(dialer.transports.count, 1)
    }

    func testStopBetweenTwoAttemptsCancelsTheNextOne() throws {
        try enrolKey()
        let scheduler = ManualScheduler()
        let statuses = Collected<RelayTunnelClient.Status>()
        let client = RelayTunnelClient(setup: try setup(scheduler: scheduler)) { statuses.add($0) }
        client.start()
        settle(client)
        dialer.transports[0].deliver(.ended(.lost))
        settle(client)
        XCTAssertEqual(statuses.values.last, .waiting(delay: 1, after: .transport(.lost)))
        client.stop()
        settle(client)
        XCTAssertEqual(statuses.values.last, .stopped(.shutdown))
        scheduler.fire(delay: 1)
        settle(client)
        XCTAssertEqual(dialer.transports.count, 1, "the scheduled attempt was cancelled")
    }

    func testTheIdleTimeoutComesFromTheInjectedClock() throws {
        try enrolKey()
        let scheduler = ManualScheduler()
        let statuses = Collected<RelayTunnelClient.Status>()
        let client = RelayTunnelClient(setup: try setup(scheduler: scheduler)) { statuses.add($0) }
        client.start()
        settle(client)
        try handshake(dialer.transports[0], client: client)
        scheduler.advance(20)
        scheduler.tick()
        settle(client)
        XCTAssertEqual(dialer.transports[0].sent.last?.type, .ping)
        scheduler.advance(40)
        scheduler.tick()
        settle(client)
        XCTAssertEqual(dialer.transports[0].sent.last, goaway(.idleTimeout))
        XCTAssertEqual(statuses.values.last, .waiting(delay: 1, after: .localGoaway(.idleTimeout)))
    }

    func testAStreamIsHandedToTheLocalTargetAndAPongGoesAheadOfQueuedData() throws {
        try enrolKey()
        let scheduler = ManualScheduler()
        let client = RelayTunnelClient(setup: try setup(scheduler: scheduler)) { _ in }
        client.start()
        settle(client)
        let transport = dialer.transports[0]
        try handshake(transport, client: client)

        transport.deliver(.open(streamID: 1, TunnelHarness.open()))
        transport.deliver(.data(streamID: 1, [0x16, 0x03]))
        settle(client)
        let local = try XCTUnwrap(localTarget.connections.first)
        XCTAssertEqual(local.calls, [], "nothing is written before the local target accepts")
        local.onEvent(.connected)
        settle(client)
        XCTAssertEqual(local.calls, [.write([0x16, 0x03]), .read(16_384)])
        local.onEvent(.wrote(2))
        settle(client)
        XCTAssertEqual(transport.sent.last, .window(streamID: 1, increment: 2))

        // The relay stops reading: the first DATA is in flight, the second waits, and a PONG overtakes it.
        transport.holdSends(true)
        local.onEvent(.bytes([1]))
        settle(client)
        local.onEvent(.bytes([2]))
        let opaque: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        transport.deliver(.ping(opaque))
        settle(client)
        transport.holdSends(false)
        settle(client)
        XCTAssertEqual(Array(transport.sent.suffix(3)),
                       [.data(streamID: 1, [1]), .pong(opaque), .data(streamID: 1, [2])])

        transport.deliver(.close(streamID: 1))
        settle(client)
        local.onEvent(.end)
        settle(client)
        XCTAssertEqual(Array(local.calls.suffix(2)), [.shutdownWrite, .close(graceful: true)])
        XCTAssertEqual(transport.sent.last, .close(streamID: 1))
    }

    func testQueuedDataAndCloseLeaveBeforeTheTransportCloses() throws {
        try enrolKey()
        let scheduler = ManualScheduler()
        let statuses = Collected<RelayTunnelClient.Status>()
        let client = RelayTunnelClient(setup: try setup(scheduler: scheduler)) { statuses.add($0) }
        client.start()
        settle(client)
        let transport = dialer.transports[0]
        try handshake(transport, client: client)
        transport.deliver(.open(streamID: 1, TunnelHarness.open()))
        settle(client)
        let local = try XCTUnwrap(localTarget.connections.first)
        local.onEvent(.connected)
        settle(client)

        // The relay drains and half-closes the last stream while it has stopped reading.
        transport.deliver(goaway(.noError, last: 1))
        transport.deliver(.close(streamID: 1))
        settle(client)
        transport.holdSends(true)
        local.onEvent(.bytes([7, 8]))
        settle(client)
        local.onEvent(.end)
        settle(client)
        // The stream is Closed and the tunnel is over, but its last DATA and CLOSE are still queued.
        XCTAssertEqual(statuses.values.last, .waiting(delay: 1, after: .relayGoaway(code: 0)))
        XCTAssertFalse(transport.isClosed, "the WebSocket closes only after the queued frames")
        transport.holdSends(false)
        settle(client)
        XCTAssertEqual(Array(transport.sent.suffix(2)), [.data(streamID: 1, [7, 8]), .close(streamID: 1)])
        XCTAssertTrue(transport.isClosed)
        XCTAssertFalse(transport.sent.contains { $0.type == .goaway }, "the relay's GOAWAY is not answered")
    }

    // MARK: - Enrolment

    /// Run an enrolment on another thread against a relay scripted per dial.
    private func enrol(script: @escaping @Sendable (Int, RelayTunnelFrame, FakeRelayTransport) -> Void)
        throws -> Result<RelayTunnelFrame.Ready, Error> {
        let scheduler = ManualScheduler(immediate: true)
        dialer.onDial = { transport, index in
            transport.onFrame = { frame, transport in script(index, frame, transport) }
            DispatchQueue.global().async { transport.deliver(.opened) }
        }
        let setup = try setup(scheduler: scheduler)
        let finished = expectation(description: "enrolment finished")
        let result = Collected<Result<RelayTunnelFrame.Ready, Error>>()
        DispatchQueue.global().async {
            result.add(Result { try RelayEnroller.enrol(token: TestRelay.token, setup: setup) })
            finished.fulfill()
        }
        wait(for: [finished], timeout: 20)
        return try XCTUnwrap(result.values.first)
    }

    /// A relay that follows its handshake rules, with a hook to lose an answer.
    private final class ScriptedRelay: @unchecked Sendable {
        // @unchecked Sendable: every property is guarded by `lock`.
        private let lock = NSLock()
        private var relay = TestRelay()
        private var hellos: [Int: RelayTunnelFrame.Hello] = [:]
        private var seenModes: [RelayTunnelFrame.Mode] = []
        /// Dial indexes whose answer to AUTH is dropped with the transport, after the relay acted on it.
        var loseAnswerOn: Set<Int> = []

        var modes: [RelayTunnelFrame.Mode] { lock.withLock { seenModes } }
        func removeToken() { lock.withLock { relay.validTokens = [] } }

        func handle(_ index: Int, _ frame: RelayTunnelFrame, _ transport: FakeRelayTransport) {
            switch frame {
            case .hello(let hello):
                let challenge = lock.withLock { () -> RelayTunnelFrame in
                    hellos[index] = hello
                    seenModes.append(hello.mode)
                    return relay.challenge
                }
                transport.deliver(challenge)
            case .auth(let auth):
                let answer = lock.withLock { () -> RelayTunnelFrame? in
                    hellos[index].map { relay.answer(hello: $0, auth: auth) }
                }
                if loseAnswerOn.contains(index) {
                    transport.deliver(.ended(.lost))
                } else if let answer {
                    transport.deliver(answer)
                    if case .goaway = answer { transport.deliver(.ended(.lost)) }
                }
            case .goaway:
                transport.deliver(.ended(.lost))
            default:
                break
            }
        }
    }

    func testEnrolmentSucceedsAndShutsItsTunnelDown() throws {
        let relay = ScriptedRelay()
        let ready = try enrol { relay.handle($0, $1, $2) }.get()
        XCTAssertEqual(ready.deviceHostname, TestRelay.deviceHostname)
        XCTAssertEqual(relay.modes, [.enrol])
        XCTAssertEqual(dialer.transports[0].sent.last, goaway(.noError))
    }

    func testALostReadyIsRecoveredByAnAttachWithTheSameKey() throws {
        let relay = ScriptedRelay()
        relay.loseAnswerOn = [0]
        let ready = try enrol { relay.handle($0, $1, $2) }.get()
        XCTAssertEqual(ready.deviceHostname, TestRelay.deviceHostname)
        XCTAssertEqual(relay.modes, [.enrol, .attach], "the spent token is not presented again")
        guard case .auth(let auth)? = dialer.transports[1].sent.dropFirst().first else { return XCTFail("no AUTH") }
        XCTAssertTrue(auth.enrolmentToken.isEmpty)
    }

    func testARefusedTokenIsReportedAfterOneAttachAttempt() throws {
        let relay = ScriptedRelay()
        relay.removeToken()
        let result = try enrol { relay.handle($0, $1, $2) }
        XCTAssertThrowsError(try result.get()) {
            XCTAssertEqual($0 as? RelayEnroller.Failure, .tokenRefused)
        }
        XCTAssertEqual(relay.modes, [.enrol, .attach])
        XCTAssertEqual(dialer.transports.count, 2)
    }

    func testAnUnreachableRelayGivesUpAfterTheAttemptLimit() throws {
        let scheduler = ManualScheduler(immediate: true)
        dialer.onDial = { transport, _ in
            DispatchQueue.global().async { transport.deliver(.ended(.connectFailed("refused"))) }
        }
        let setup = try setup(scheduler: scheduler)
        let finished = expectation(description: "enrolment finished")
        let failure = Collected<RelayEnroller.Failure?>()
        DispatchQueue.global().async {
            do {
                _ = try RelayEnroller.enrol(token: TestRelay.token, setup: setup)
                failure.add(nil)
            } catch {
                failure.add(error as? RelayEnroller.Failure)
            }
            finished.fulfill()
        }
        wait(for: [finished], timeout: 20)
        XCTAssertEqual(failure.values, [.gaveUp(.transport(.connectFailed("refused")))])
        XCTAssertEqual(
            failure.values.first??.errorDescription,
            "The relay could not be reached after 6 attempts (last: could not connect: refused).",
            "the last attempt is named in words, not as a Swift value")
        XCTAssertEqual(dialer.transports.count, RelayEnroller.maxAttempts)
        XCTAssertEqual(scheduler.delays, [1, 2, 4, 8, 16], "the waits between attempts follow the backoff, and none follows the last")
    }
}
