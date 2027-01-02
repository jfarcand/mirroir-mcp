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
// ABOUTME: What a relay can make this Mac hold: the bytes it may send ahead across all streams, and the frames queued for it.
// ABOUTME: A relay that stops reading gets its PONGs dropped, its DATA held back at the local socket, and the tunnel ended on any other overflow.

import Foundation
import XCTest
@testable import mirroir_mcp

final class RelayTunnelBoundsTests: XCTestCase {

    // MARK: - Bytes the relay may send ahead

    /// Open streams 1 through `count` and return the actions of the last OPEN.
    @discardableResult
    private func open(_ count: UInt32, on harness: TunnelHarness) -> [RelayTunnelSession.Action] {
        var last: [RelayTunnelSession.Action] = []
        for id in 1...count { last = harness.relaySends(.open(streamID: id, TunnelHarness.open())) }
        return last
    }

    func testTheLargestLegalLimitsAreCappedByTheReceiveBudget() {
        let window = RelayTunnelLimits.initialWindowRange.upperBound
        let harness = TunnelHarness.ready(maxStreams: RelayTunnelLimits.maxStreamsRange.upperBound,
                                          initialWindow: window)
        let accepted = UInt32(RelayTunnelLimits.maxReceiveBuffer / Int(window))
        XCTAssertEqual(open(accepted, on: harness), [.connectLocal(streamID: accepted, preface: [])])
        XCTAssertEqual(harness.relaySends(.open(streamID: accepted + 1, TunnelHarness.open())),
                       [.send(reset(accepted + 1, .refusedStream))],
                       "a stream past the budget is refused, and the tunnel is kept")
        XCTAssertLessThanOrEqual(harness.session.streams.count * Int(window), RelayTunnelLimits.maxReceiveBuffer)
    }

    func testTheRelaysDefaultLimitsAreAdmittedInFull() {
        let harness = TunnelHarness.ready(maxStreams: 64, initialWindow: 262_144)
        XCTAssertEqual(open(64, on: harness), [.connectLocal(streamID: 64, preface: [])])
        XCTAssertEqual(harness.relaySends(.open(streamID: 65, TunnelHarness.open())),
                       [.send(reset(65, .refusedStream))], "max_streams still refuses the 65th")
    }

    func testManySmallStreamsWithinTheBudgetAreAdmitted() {
        let streams = RelayTunnelLimits.maxStreamsRange.upperBound
        let harness = TunnelHarness.ready(maxStreams: streams, initialWindow: RelayTunnelLimits.initialWindowRange.lowerBound)
        XCTAssertEqual(open(UInt32(streams), on: harness), [.connectLocal(streamID: UInt32(streams), preface: [])])
    }

    // MARK: - Frames queued for a relay that stopped reading

    private let dialer = FakeRelayDialer()
    private let localTarget = FakeLocalTarget()
    private let key = InMemoryDeviceKey()

    /// Let the client's queue run everything queued so far, several hops deep.
    private func settle(_ client: RelayTunnelClient) {
        for _ in 0..<6 {
            let done = DispatchSemaphore(value: 0)
            client.afterPending { done.signal() }
            XCTAssertEqual(done.wait(timeout: .now() + 5), .success, "the client's queue is stuck")
        }
    }

    /// Settle until `transport` has taken every frame queued for it: each frame sent is one more hop.
    private func drain(_ client: RelayTunnelClient, _ transport: FakeRelayTransport) {
        var count = -1
        while transport.sent.count != count {
            count = transport.sent.count
            settle(client)
        }
    }

    /// A client whose tunnel is READY with `limits`, and its transport.
    private func readyClient(limits: RelayTunnelFrame.Ready? = nil, statuses: Collected<RelayTunnelClient.Status>)
        throws -> (RelayTunnelClient, FakeRelayTransport) {
        var relay = TestRelay()
        if let limits { relay.limits = limits }
        relay.enrolled.insert(try XCTUnwrap(RelayTunnelSignature.thumbprint(publicKey: key.publicKey)))
        let setup = RelayTunnelSetup(endpoint: try RelayEndpoint("https://\(TestRelay.hostname)"), key: key,
                                     dependencies: .init(dialer: dialer, localTarget: localTarget,
                                                         scheduler: ManualScheduler()),
                                     proxyHeader: false, random: { $0.upperBound })
        let client = RelayTunnelClient(setup: setup) { statuses.add($0) }
        client.start()
        settle(client)
        let transport = try XCTUnwrap(dialer.transports.first)
        transport.deliver(.opened)
        settle(client)
        guard case .hello(let hello)? = transport.sent.first else { throw CocoaError(.featureUnsupported) }
        transport.deliver(relay.challenge)
        settle(client)
        guard case .auth(let auth)? = transport.sent.dropFirst().first else { throw CocoaError(.featureUnsupported) }
        transport.deliver(relay.answer(hello: hello, auth: auth))
        settle(client)
        return (client, transport)
    }

    /// More control frames than the queue holds.
    private var flood: Int { RelayTunnelConnection.controlQueueLimit + 100 }

    func testPongsPastTheQueueBoundAreDroppedAndTheTunnelIsKept() throws {
        let statuses = Collected<RelayTunnelClient.Status>()
        let (client, transport) = try readyClient(statuses: statuses)
        transport.holdSends(true)
        for index in 0..<flood { transport.deliver(.ping(RelayTunnelCodec.bigEndian(UInt64(index)))) }
        settle(client)
        transport.holdSends(false)
        drain(client, transport)
        let pongs = transport.sent.filter { $0.type == .pong }.count
        // One PONG was handed to the transport before it stopped completing sends.
        XCTAssertLessThanOrEqual(pongs, RelayTunnelConnection.controlQueueLimit + 1)
        XCTAssertGreaterThanOrEqual(pongs, RelayTunnelConnection.controlQueueLimit)
        XCTAssertFalse(transport.sent.contains { $0.type == .goaway })
        XCTAssertFalse(transport.isClosed)
    }

    func testAResetPastTheQueueBoundEndsTheTunnelWithAnInternalError() throws {
        let statuses = Collected<RelayTunnelClient.Status>()
        let (client, transport) = try readyClient(statuses: statuses)
        transport.holdSends(true)
        // Each OPEN for another name is answered with a RESET.
        for id in 1...UInt32(flood) {
            transport.deliver(.open(streamID: id, TunnelHarness.open(sni: "other.relay.example")))
        }
        settle(client)
        XCTAssertEqual(statuses.values.last, .waiting(delay: 1, after: .localGoaway(.internalError)))
        transport.holdSends(false)
        drain(client, transport)
        let sent = transport.sent
        XCTAssertLessThanOrEqual(sent.filter { $0.type == .reset }.count, RelayTunnelConnection.controlQueueLimit + 1)
        // The RESET in flight, the queue full behind it, then the one that finds no room.
        XCTAssertEqual(sent.last, goaway(.internalError, last: UInt32(RelayTunnelConnection.controlQueueLimit + 2)))
        XCTAssertTrue(transport.isClosed)
    }

    /// Two streams whose frames wait because the relay stopped taking them, and how many were sent before.
    private func twoWaitingStreams() throws -> (client: RelayTunnelClient, transport: FakeRelayTransport, sent: Int) {
        let limits = RelayTunnelFrame.Ready(deviceHostname: TestRelay.deviceHostname, maxStreams: 2,
                                            initialWindow: 262_144, pingIntervalSecs: 20, idleTimeoutSecs: 60)
        let (client, transport) = try readyClient(limits: limits, statuses: Collected<RelayTunnelClient.Status>())
        for id: UInt32 in 1...2 { transport.deliver(.open(streamID: id, TunnelHarness.open())) }
        settle(client)
        localTarget.connections.forEach { $0.onEvent(.connected) }
        settle(client)
        transport.holdSends(true)
        for byte: UInt8 in 1...5 {
            localTarget.connections[0].onEvent(.bytes([byte]))
            localTarget.connections[1].onEvent(.bytes([byte]))
        }
        settle(client)
        return (client, transport, transport.sent.count)
    }

    /// What leaves after `events` on the first stream, once the relay takes frames again.
    private func sent(after events: [LocalTargetEvent]) throws -> [RelayTunnelFrame] {
        let (client, transport, before) = try twoWaitingStreams()
        for event in events { localTarget.connections[0].onEvent(event) }
        settle(client)
        transport.holdSends(false)
        drain(client, transport)
        let after = Array(transport.sent.dropFirst(before))
        XCTAssertEqual(after.filter { $0.type == .data && $0.streamID == 2 }.count, 5, "the other stream loses nothing")
        return after
    }

    func testAStreamServeGaveUpSendsNothingMoreThanItsReset() throws {
        let after = try sent(after: [.aborted])
        XCTAssertEqual(after.first, reset(1, .cancelled), "ahead of the other stream's picture too")
        XCTAssertEqual(after.filter { $0.streamID == 1 }.count, 1, "nothing of the stream after that")
    }

    func testAStreamGivenUpAfterItFailedLosesWhatStillWaited() throws {
        let after = try sent(after: [.failed, .aborted, .aborted])
        XCTAssertEqual(after.first, reset(1, .cancelled))
        XCTAssertLessThanOrEqual(after.filter { $0.streamID == 1 && $0.type != .reset }.count, 0)
    }

    func testAnAnswerWrittenJustBeforeTheConnectionFailedStillArrives() throws {
        // As a 401 to a request whose body comes after serve closed the connection.
        let after = try sent(after: [.end, .failed]).filter { $0.streamID == 1 }
        XCTAssertGreaterThanOrEqual(after.filter { $0.type == .data }.count, 4, "one was handed over before")
        XCTAssertEqual(after.suffix(2), [.close(streamID: 1), reset(1, .cancelled)])
    }

    func testWindowUpdatesQueuedForAStalledRelayAddUpInsteadOfFillingTheQueue() throws {
        let statuses = Collected<RelayTunnelClient.Status>()
        let limits = RelayTunnelFrame.Ready(deviceHostname: TestRelay.deviceHostname, maxStreams: 2,
                                            initialWindow: 262_144, pingIntervalSecs: 20, idleTimeoutSecs: 60)
        let (client, transport) = try readyClient(limits: limits, statuses: statuses)
        transport.deliver(.open(streamID: 1, TunnelHarness.open()))
        settle(client)
        let local = try XCTUnwrap(localTarget.connections.first)
        local.onEvent(.connected)
        settle(client)
        // A heavy download while the uplink is stalled: every byte the socket takes returns its credit.
        transport.holdSends(true)
        let updates = 3 * RelayTunnelConnection.controlQueueLimit
        for _ in 0..<updates {
            transport.deliver(.data(streamID: 1, [7]))
            local.onEvent(.wrote(1))
        }
        settle(client)
        XCTAssertFalse(transport.isClosed, "an honest relay under backpressure keeps its tunnel")
        transport.holdSends(false)
        drain(client, transport)
        let windows = transport.sent.compactMap { frame -> UInt32? in
            if case .window(1, let increment) = frame { return increment }
            return nil
        }
        XCTAssertEqual(windows.reduce(0, +), UInt32(updates), "no credit is lost")
        XCTAssertLessThanOrEqual(windows.count, 2, "one in flight, the rest added to the one queued")
        XCTAssertFalse(transport.sent.contains { $0.type == .goaway })
    }

    func testDataWaitsAtTheLocalSocketWhileTheRelayIsNotReading() throws {
        let statuses = Collected<RelayTunnelClient.Status>()
        let limits = RelayTunnelFrame.Ready(deviceHostname: TestRelay.deviceHostname, maxStreams: 2,
                                            initialWindow: 262_144, pingIntervalSecs: 20, idleTimeoutSecs: 60)
        let (client, transport) = try readyClient(limits: limits, statuses: statuses)
        transport.deliver(.open(streamID: 1, TunnelHarness.open()))
        settle(client)
        let local = try XCTUnwrap(localTarget.connections.first)
        local.onEvent(.connected)
        settle(client)
        transport.holdSends(true)
        // Each read the tunnel asks for is answered with one byte.
        var answered = 0
        while answered < 100, local.calls.filter({ if case .read = $0 { return true } else { return false } }).count > answered {
            local.onEvent(.bytes([UInt8(truncatingIfNeeded: answered)]))
            answered += 1
            settle(client)
        }
        XCTAssertLessThanOrEqual(answered, RelayTunnelConnection.dataQueueLimit + 1,
                                 "no read is asked for while the DATA queue is full")
        transport.holdSends(false)
        drain(client, transport)
        let reads = local.calls.filter { if case .read = $0 { return true } else { return false } }.count
        XCTAssertEqual(reads, answered + 1, "reading resumes once the queue drains")
        XCTAssertEqual(transport.sent.filter { $0.type == .data }.count, answered)
    }
}
