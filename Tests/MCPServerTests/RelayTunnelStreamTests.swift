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
// ABOUTME: The relay tunnel's stream rules: opening, ids, credit in both directions, half-close and resets.
// ABOUTME: Driven through the codec by the in-test relay of RelayTestSupport; no socket is opened.

import XCTest
@testable import mirroir_mcp

final class RelayTunnelStreamTests: XCTestCase {

    private let tunnelFailure: [RelayTunnelSession.Action] = [
        .send(goaway(.protocolError, last: 1)), .closeLocal(streamID: 1, graceful: true), .closeTransport,
        .ended(.localGoaway(.protocolError))]

    // MARK: - Opening

    func testAnOpenConnectsToTheLocalTargetAndReadsOnceItAccepts() {
        let harness = TunnelHarness.ready()
        XCTAssertEqual(harness.relaySends(.open(streamID: 1, TunnelHarness.open())),
                       [.connectLocal(streamID: 1, preface: [])])
        XCTAssertEqual(harness.local(1, .connected), [.readLocal(streamID: 1, max: 16_384)])
    }

    func testTheProxyOptionPutsTheHeaderInFrontOfTheStream() throws {
        let harness = TunnelHarness.ready(proxyHeader: true)
        let expected = try RelayFixtures.load("proxy-v2/tcp4").bytes
        XCTAssertEqual(harness.relaySends(.open(streamID: 1, TunnelHarness.open())),
                       [.connectLocal(streamID: 1, preface: expected)])
    }

    func testAnOpenForAnotherNameIsRefusedAndConnectsNowhere() {
        let harness = TunnelHarness.ready()
        XCTAssertEqual(harness.relaySends(.open(streamID: 1, TunnelHarness.open(sni: "other.relay.example"))),
                       [.send(reset(1, .refusedStream))])
        XCTAssertEqual(harness.relaySends(.data(streamID: 1, [1])), [], "the refused id is retired")
    }

    func testStreamsAboveTheLimitAreRefused() {
        let harness = TunnelHarness.ready(maxStreams: 2)
        harness.openConnected(1)
        harness.openConnected(2)
        XCTAssertEqual(harness.relaySends(.open(streamID: 3, TunnelHarness.open())),
                       [.send(reset(3, .refusedStream))])
        // A closed stream frees its slot.
        harness.relaySends(.reset(streamID: 1, code: RelayErrorCode.cancelled.rawValue))
        XCTAssertEqual(harness.relaySends(.open(streamID: 4, TunnelHarness.open())),
                       [.connectLocal(streamID: 4, preface: [])])
    }

    func testAnOpenIdThatDoesNotGrowIsATunnelError() {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        XCTAssertEqual(harness.relaySends(.open(streamID: 1, TunnelHarness.open())), tunnelFailure)
    }

    func testAFrameForAnIdNeverOpenedIsATunnelError() {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        XCTAssertEqual(harness.relaySends(.window(streamID: 2, increment: 1)), tunnelFailure)
    }

    func testFramesForARetiredIdAreIgnored() {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        harness.relaySends(.reset(streamID: 1, code: RelayErrorCode.cancelled.rawValue))
        for frame in [RelayTunnelFrame.data(streamID: 1, [1]), .window(streamID: 1, increment: 5),
                      .close(streamID: 1), .reset(streamID: 1, code: 1)] {
            XCTAssertEqual(harness.relaySends(frame), [], "\(frame.type) on a retired id")
        }
        XCTAssertEqual(harness.session.phase, .ready)
    }

    func testTheLocalTargetHasFiveSecondsToAccept() {
        let harness = TunnelHarness.ready()
        harness.relaySends(.open(streamID: 1, TunnelHarness.open()))
        XCTAssertEqual(harness.advance(4.9), [])
        XCTAssertEqual(harness.advance(0.1), [.send(reset(1, .connectFailed)),
                                              .closeLocal(streamID: 1, graceful: false)])
        XCTAssertEqual(harness.local(1, .connected), [], "a late accept changes nothing")
    }

    func testARefusedLocalConnectionResetsTheStream() {
        let harness = TunnelHarness.ready()
        harness.relaySends(.open(streamID: 1, TunnelHarness.open()))
        XCTAssertEqual(harness.local(1, .connectFailed), [.send(reset(1, .connectFailed)),
                                                          .closeLocal(streamID: 1, graceful: false)])
    }

    // MARK: - Relay to local target

    func testDataThatArrivesDuringTheConnectIsHeldAndWrittenInOrder() {
        let harness = TunnelHarness.ready()
        harness.relaySends(.open(streamID: 1, TunnelHarness.open()))
        XCTAssertEqual(harness.relaySends(.data(streamID: 1, [1, 2])), [])
        XCTAssertEqual(harness.relaySends(.data(streamID: 1, [3])), [])
        XCTAssertEqual(harness.local(1, .connected), [
            .writeLocal(streamID: 1, [1, 2]), .writeLocal(streamID: 1, [3]), .readLocal(streamID: 1, max: 16_384)])
    }

    func testCreditIsReturnedOnlyForBytesTheSocketTook() {
        let harness = TunnelHarness.ready(initialWindow: 16_384)
        harness.openConnected(1)
        let chunk = [UInt8](repeating: 7, count: 6_000)
        XCTAssertEqual(harness.relaySends(.data(streamID: 1, chunk)), [.writeLocal(streamID: 1, chunk)])
        XCTAssertEqual(harness.relaySends(.data(streamID: 1, chunk)), [.writeLocal(streamID: 1, chunk)],
                       "receiving returns no credit")
        // 6000 written of 12000 held: under half a window and bytes still held, so nothing goes back yet.
        XCTAssertEqual(harness.local(1, .wrote(6_000)), [])
        // The rest is written: nothing is held, so all of it goes back.
        XCTAssertEqual(harness.local(1, .wrote(6_000)), [.send(.window(streamID: 1, increment: 12_000))])
    }

    func testCreditGoesBackAtHalfAWindowEvenWhileBytesAreHeld() {
        let harness = TunnelHarness.ready(initialWindow: 16_384)
        harness.openConnected(1)
        harness.relaySends(.data(streamID: 1, [UInt8](repeating: 1, count: 9_000)))
        harness.relaySends(.data(streamID: 1, [UInt8](repeating: 2, count: 7_000)))
        XCTAssertEqual(harness.local(1, .wrote(9_000)), [.send(.window(streamID: 1, increment: 9_000))])
    }

    func testDataBeyondTheGrantedCreditResetsTheStreamAndKeepsTheTunnel() {
        let harness = TunnelHarness.ready(initialWindow: 16_384)
        harness.openConnected(1)
        harness.openConnected(2)
        harness.relaySends(.data(streamID: 1, [UInt8](repeating: 1, count: 16_384)))
        XCTAssertEqual(harness.relaySends(.data(streamID: 1, [1])), [
            .send(reset(1, .flowControlError)), .closeLocal(streamID: 1, graceful: false)],
                       "the payload is dropped, the stream reset")
        XCTAssertEqual(harness.session.phase, .ready)
        XCTAssertEqual(harness.relaySends(.data(streamID: 2, [5])), [.writeLocal(streamID: 2, [5])],
                       "the other stream goes on")
        XCTAssertEqual(harness.relaySends(.ping([UInt8](repeating: 3, count: 8))).count, 1, "the tunnel stays up")
    }

    func testAWindowAboveTheInitialWindowResetsTheStream() {
        let harness = TunnelHarness.ready(initialWindow: 16_384)
        harness.openConnected(1)
        XCTAssertEqual(harness.relaySends(.window(streamID: 1, increment: 1)), [
            .send(reset(1, .flowControlError)), .closeLocal(streamID: 1, graceful: false)])
        XCTAssertEqual(harness.session.phase, .ready)
    }

    // MARK: - Local target to relay

    func testLocalBytesSpendCreditAndReadingStopsAtZero() {
        let harness = TunnelHarness.ready(initialWindow: 20_000)
        XCTAssertEqual(harness.openConnected(1), [.readLocal(streamID: 1, max: 16_384)])
        let first = [UInt8](repeating: 1, count: 16_384)
        XCTAssertEqual(harness.local(1, .bytes(first)), [
            .send(.data(streamID: 1, first)), .readLocal(streamID: 1, max: 3_616)],
                       "the next read is no larger than the credit left")
        let second = [UInt8](repeating: 2, count: 3_616)
        XCTAssertEqual(harness.local(1, .bytes(second)), [.send(.data(streamID: 1, second))],
                       "no credit: the local socket is not read")
        XCTAssertEqual(harness.relaySends(.window(streamID: 1, increment: 100)),
                       [.readLocal(streamID: 1, max: 100)])
        XCTAssertEqual(harness.relaySends(.window(streamID: 1, increment: 50)), [],
                       "one read at a time")
    }

    // MARK: - Half-close

    func testTheRelayClosesFirst() {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        XCTAssertEqual(harness.relaySends(.close(streamID: 1)), [.shutdownLocalWrite(streamID: 1)])
        // The local target may still answer on the half that stays open.
        XCTAssertEqual(harness.local(1, .bytes([4, 5])), [
            .send(.data(streamID: 1, [4, 5])), .readLocal(streamID: 1, max: 16_382)])
        XCTAssertEqual(harness.local(1, .end), [.send(.close(streamID: 1)), .closeLocal(streamID: 1, graceful: true)])
        XCTAssertEqual(harness.relaySends(.data(streamID: 1, [1])), [], "Closed by two CLOSE frames: retired")
    }

    func testTheLocalTargetClosesFirst() {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        XCTAssertEqual(harness.local(1, .end), [.send(.close(streamID: 1))])
        XCTAssertEqual(harness.relaySends(.data(streamID: 1, [9])), [.writeLocal(streamID: 1, [9])],
                       "DATA may still arrive")
        XCTAssertEqual(harness.local(1, .wrote(1)), [.send(.window(streamID: 1, increment: 1))])
        XCTAssertEqual(harness.relaySends(.window(streamID: 1, increment: 1)), [
            .send(reset(1, .flowControlError)), .closeLocal(streamID: 1, graceful: false)],
                       "credit above the initial window stays a violation after a half-close")
    }

    func testBothCloseAndTheSocketClosesAfterItsLastBytes() {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        harness.local(1, .end)
        XCTAssertEqual(harness.relaySends(.close(streamID: 1)), [.closeLocal(streamID: 1, graceful: true)])
        XCTAssertEqual(harness.local(1, .wrote(3)), [], "a late write report of a Closed stream is ignored")
    }

    func testDataOrCloseAfterTheRelaysCloseIsAStreamError() {
        for frame in [RelayTunnelFrame.data(streamID: 1, [1]), .close(streamID: 1)] {
            let harness = TunnelHarness.ready()
            harness.openConnected(1)
            harness.relaySends(.close(streamID: 1))
            XCTAssertEqual(harness.relaySends(frame), [
                .send(reset(1, .protocolError)), .closeLocal(streamID: 1, graceful: false)], "\(frame.type)")
            XCTAssertEqual(harness.session.phase, .ready)
        }
    }

    func testACloseDuringTheConnectShutsTheWriteHalfAfterTheHeldBytes() {
        let harness = TunnelHarness.ready()
        harness.relaySends(.open(streamID: 1, TunnelHarness.open()))
        harness.relaySends(.data(streamID: 1, [1]))
        XCTAssertEqual(harness.relaySends(.close(streamID: 1)), [])
        XCTAssertEqual(harness.local(1, .connected), [
            .writeLocal(streamID: 1, [1]), .shutdownLocalWrite(streamID: 1), .readLocal(streamID: 1, max: 16_384)])
    }

    // MARK: - Resets

    func testAResetClosesTheSocketAtOnceAndIsNotAnswered() {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        XCTAssertEqual(harness.relaySends(.reset(streamID: 1, code: 0xffff)),
                       [.closeLocal(streamID: 1, graceful: false)])
    }

    func testALocalSocketErrorResetsWithCancelled() {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        XCTAssertEqual(harness.local(1, .failed), [.send(reset(1, .cancelled)),
                                                   .closeLocal(streamID: 1, graceful: false)])
    }
}
