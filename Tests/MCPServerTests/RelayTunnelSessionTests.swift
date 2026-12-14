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
// ABOUTME: The relay tunnel's handshake, keepalive, GOAWAY and violation rules, driven by an in-test relay built from the codec.
// ABOUTME: No socket and no real clock: the state machine takes messages and ticks, and its actions are compared.

import CryptoKit
import XCTest
@testable import mirroir_mcp

final class RelayTunnelSessionTests: XCTestCase {

    // MARK: - Handshake

    func testAttachHandshakeSignsTheChallengeAndBecomesReady() throws {
        let harness = TunnelHarness()
        let thumbprint = try XCTUnwrap(RelayTunnelSignature.thumbprint(publicKey: harness.key.publicKey))
        harness.relay.enrolled.insert(thumbprint)

        let hello = try XCTUnwrap(harness.feed(.opened).first?.frame)
        XCTAssertEqual(hello, .hello(.init(mode: .attach, publicKey: harness.key.publicKey, agent: "test/1")))
        let auth = try XCTUnwrap(harness.relaySends(harness.relay.challenge).first?.frame)
        guard case .auth(let proof) = auth, case .hello(let announced) = hello else { return XCTFail("\(auth)") }
        XCTAssertTrue(proof.enrolmentToken.isEmpty)
        let signed = try XCTUnwrap(RelayTunnelSignature.signedBytes(
            mode: .attach, relayHostname: TestRelay.hostname, nonce: harness.relay.nonce,
            publicKey: harness.key.publicKey, enrolmentToken: []))
        XCTAssertTrue(RelayTunnelSignature.verify(signature: proof.signature, over: signed,
                                                  publicKey: harness.key.publicKey))
        XCTAssertTrue(harness.session.authSent)

        let answer = harness.relay.answer(hello: announced, auth: proof)
        XCTAssertEqual(harness.relaySends(answer), [.ready(harness.relay.limits)])
        XCTAssertEqual(harness.session.phase, .ready)
        XCTAssertEqual(harness.session.readyAt, harness.now)
    }

    func testEnrolHandshakePresentsTheTokenAndSignsItsHash() throws {
        let harness = TunnelHarness(token: TestRelay.token)
        guard case .send(.hello(let hello))? = harness.feed(.opened).first else { return XCTFail("no HELLO") }
        XCTAssertEqual(hello.mode, .enrol)
        guard case .send(.auth(let auth))? = harness.relaySends(harness.relay.challenge).first else {
            return XCTFail("no AUTH")
        }
        XCTAssertEqual(auth.enrolmentToken, TestRelay.token)
        XCTAssertEqual(harness.relaySends(harness.relay.answer(hello: hello, auth: auth)),
                       [.ready(harness.relay.limits)])
        // The token is spent: a second enrolment of the same key is refused with the one enrolment code.
        XCTAssertEqual(harness.relay.answer(hello: hello, auth: auth), goaway(.enrolmentRejected))
    }

    func testAWrongSignatureIsRefusedByTheRelayAndEndsTheTunnel() throws {
        // The device announces one key and signs with another.
        let announced = P256.Signing.PrivateKey()
        let harness = TunnelHarness(key: InMemoryDeviceKey(announcing: announced))
        let thumbprint = try XCTUnwrap(RelayTunnelSignature.thumbprint(publicKey: harness.key.publicKey))
        harness.relay.enrolled.insert(thumbprint)

        let actions = harness.handshake()
        XCTAssertEqual(actions, [.closeTransport, .ended(.relayGoaway(code: RelayErrorCode.authFailed.rawValue))])
        XCTAssertEqual(harness.session.phase, .ended)
        var backoff = RelayReconnectPolicy.Backoff()
        XCTAssertEqual(RelayReconnectPolicy.decide(after: .relayGoaway(code: RelayErrorCode.authFailed.rawValue),
                                                   readyFor: nil, backoff: &backoff, random: { $0.upperBound }),
                       .stop(.authFailed))
    }

    func testAnUnknownKeyIsRefusedLikeABadSignature() {
        let harness = TunnelHarness()
        XCTAssertEqual(harness.handshake().last, .ended(.relayGoaway(code: RelayErrorCode.authFailed.rawValue)))
    }

    func testAChallengeForAnotherHostnameIsNeverSigned() {
        let harness = TunnelHarness(hostname: "tunnel.other.example")
        harness.feed(.opened)
        let actions = harness.relaySends(harness.relay.challenge)
        XCTAssertEqual(actions, [.send(goaway(.protocolError)), .closeTransport, .ended(.localGoaway(.protocolError))])
        XCTAssertEqual(harness.key.signatureCount, 0)
        XCTAssertFalse(harness.session.authSent)
    }

    func testAKeyThatCannotSignEndsTheTunnelWithoutAuth() {
        let harness = TunnelHarness()
        harness.key.fails = true
        harness.feed(.opened)
        let actions = harness.relaySends(harness.relay.challenge)
        XCTAssertEqual(actions, [.send(goaway(.internalError)), .closeTransport, .ended(.keyFailed)])
    }

    func testTheHandshakeTimesOutAfterTenSeconds() {
        let harness = TunnelHarness()
        harness.feed(.opened)
        XCTAssertEqual(harness.advance(9.9), [])
        XCTAssertEqual(harness.advance(0.1), [.send(goaway(.handshakeTimeout)), .closeTransport,
                                              .ended(.localGoaway(.handshakeTimeout))])
        XCTAssertEqual(harness.advance(100), [], "nothing follows the end")
    }

    func testHandshakeFramesOutOfOrderAreProtocolErrors() {
        let failure: [RelayTunnelSession.Action] = [
            .send(goaway(.protocolError)), .closeTransport, .ended(.localGoaway(.protocolError))]
        let ready = TestRelay().limits

        let early = TunnelHarness()
        early.feed(.opened)
        XCTAssertEqual(early.relaySends(.ready(ready)), failure, "READY before CHALLENGE")

        let pinged = TunnelHarness()
        pinged.feed(.opened)
        XCTAssertEqual(pinged.relaySends(.ping([UInt8](repeating: 1, count: 8))), failure, "PING before READY")

        let twice = TunnelHarness()
        twice.feed(.opened)
        twice.relaySends(twice.relay.challenge)
        XCTAssertEqual(twice.relaySends(twice.relay.challenge), failure, "CHALLENGE repeated")

        for frame in [RelayTunnelFrame.ready(ready), TestRelay().challenge,
                      .hello(.init(mode: .attach, publicKey: InMemoryDeviceKey().publicKey, agent: "")),
                      .auth(.init(signature: [UInt8](repeating: 0, count: 64), enrolmentToken: []))] {
            let harness = TunnelHarness.ready()
            XCTAssertEqual(harness.relaySends(frame), failure, "\(frame.type) after READY")
        }
    }

    func testAGoawayDuringTheHandshakeEndsItWithoutAnAnswer() {
        let harness = TunnelHarness()
        harness.feed(.opened)
        XCTAssertEqual(harness.relaySends(goaway(.rateLimited)),
                       [.closeTransport, .ended(.relayGoaway(code: RelayErrorCode.rateLimited.rawValue))])
    }

    // MARK: - Messages that are not frames

    func testAnOversizeFrameIsATunnelErrorWithFrameTooLarge() throws {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        let oversize = try RelayFixtures.load("frames/invalid/length-field-oversize").bytes
        XCTAssertEqual(harness.feed(.binary(oversize)), [
            .send(goaway(.frameTooLarge, last: 1)), .closeLocal(streamID: 1, graceful: true), .closeTransport,
            .ended(.localGoaway(.frameTooLarge))])
    }

    func testOtherUndecodableMessagesNameTheirOwnCode() throws {
        let version = TunnelHarness.ready()
        XCTAssertEqual(version.feed(.binary(try RelayFixtures.load("frames/invalid/version-one").bytes)).first,
                       .send(goaway(.unsupportedVersion)))
        let unknown = TunnelHarness.ready()
        XCTAssertEqual(unknown.feed(.binary(try RelayFixtures.load("frames/invalid/type-unknown").bytes)).first,
                       .send(goaway(.protocolError)))
        let oversize = TunnelHarness.ready()
        XCTAssertEqual(oversize.feed(.oversize), [.send(goaway(.frameTooLarge)), .closeTransport,
                                                  .ended(.localGoaway(.frameTooLarge))],
                       "a message the transport refused to reassemble")
        let text = TunnelHarness.ready()
        XCTAssertEqual(text.feed(.text), [.send(goaway(.protocolError)), .closeTransport,
                                          .ended(.localGoaway(.protocolError))])
    }

    // MARK: - Keepalive

    func testAPingIsAnsweredWithItsOwnBytes() {
        let harness = TunnelHarness.ready()
        let opaque: [UInt8] = [9, 8, 7, 6, 5, 4, 3, 2]
        XCTAssertEqual(harness.relaySends(.ping(opaque)), [.send(.pong(opaque))])
        XCTAssertEqual(harness.relaySends(.pong(opaque)), [], "a PONG that matches no PING is ignored")
    }

    func testOnePingPerQuietIntervalThenTheIdleTimeout() {
        let harness = TunnelHarness.ready()
        XCTAssertEqual(harness.advance(19), [])
        let first = harness.advance(1)
        guard case .send(.ping(let opaque))? = first.first, first.count == 1 else { return XCTFail("\(first)") }
        XCTAssertEqual(opaque.count, RelayTunnelLimits.pingSize)
        XCTAssertEqual(harness.advance(1), [], "no second PING inside the interval")
        XCTAssertEqual(harness.advance(19).count, 1, "a PING after another quiet interval")
        XCTAssertEqual(harness.advance(19), [])
        XCTAssertEqual(harness.advance(1), [.send(goaway(.idleTimeout)), .closeTransport,
                                            .ended(.localGoaway(.idleTimeout))])
    }

    func testAnyValidFrameIsActivity() {
        let harness = TunnelHarness.ready()
        harness.advance(15)
        harness.relaySends(.pong([UInt8](repeating: 0, count: 8)))
        XCTAssertEqual(harness.advance(15), [], "the PONG reset the quiet interval")
        XCTAssertEqual(harness.advance(5).count, 1)
    }

    func testWhatThisSideSendsDoesNotPostponeItsPing() {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        XCTAssertEqual(harness.advance(19), [])
        // The connector sends DATA; the relay stays silent. Only frames received count as activity.
        XCTAssertEqual(harness.local(1, .bytes([1, 2, 3])).first, .send(.data(streamID: 1, [1, 2, 3])))
        let actions = harness.advance(1)
        guard case .send(.ping)? = actions.first, actions.count == 1 else {
            return XCTFail("a PING is due 20 s after the last frame received: \(actions)")
        }
    }

    // MARK: - GOAWAY

    func testAPlannedShutdownByTheRelayLetsStreamsFinish() {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        XCTAssertEqual(harness.relaySends(goaway(.noError, last: 1)), [], "open streams go on")
        XCTAssertEqual(harness.relaySends(.open(streamID: 2, TunnelHarness.open())),
                       [.send(reset(2, .refusedStream))], "no stream is taken after a GOAWAY")
        XCTAssertEqual(harness.relaySends(.data(streamID: 1, [1, 2, 3])), [.writeLocal(streamID: 1, [1, 2, 3])])
        XCTAssertEqual(harness.relaySends(goaway(.replaced)), [], "a second GOAWAY is ignored")
        XCTAssertEqual(harness.relaySends(.reset(streamID: 1, code: RelayErrorCode.cancelled.rawValue)), [
            .closeLocal(streamID: 1, graceful: false), .closeTransport,
            .ended(.relayGoaway(code: RelayErrorCode.noError.rawValue))])
    }

    func testADrainingTunnelClosesAfterThirtySeconds() {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        harness.relaySends(goaway(.noError, last: 1))
        harness.now += 29
        XCTAssertEqual(harness.relaySends(.pong([UInt8](repeating: 0, count: 8))), [])
        XCTAssertEqual(harness.advance(1), [.closeLocal(streamID: 1, graceful: true), .closeTransport,
                                            .ended(.relayGoaway(code: RelayErrorCode.noError.rawValue))])
    }

    func testAnyOtherGoawayClosesEveryStreamAtOnceAndIsNotAnswered() {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        harness.openConnected(2)
        XCTAssertEqual(harness.relaySends(goaway(.replaced, last: 2)), [
            .closeLocal(streamID: 1, graceful: true), .closeLocal(streamID: 2, graceful: true), .closeTransport,
            .ended(.relayGoaway(code: RelayErrorCode.replaced.rawValue))])
    }

    func testWhenTheTunnelEndsEachSocketTakesTheBytesAlreadyReceivedThenCloses() {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        // Stream 2 is still connecting: it has no socket to write to.
        harness.relaySends(.open(streamID: 2, TunnelHarness.open()))
        harness.relaySends(.data(streamID: 2, [9]))
        XCTAssertEqual(harness.relaySends(.data(streamID: 1, [1, 2, 3])), [.writeLocal(streamID: 1, [1, 2, 3])])
        // The write is not acknowledged yet when the tunnel ends: the close waits for it instead of dropping it.
        XCTAssertEqual(harness.relaySends(goaway(.noError, last: 2)), [], "a planned shutdown lets streams go on")
        XCTAssertEqual(harness.feed(.transportEnded(.lost)), [
            .closeLocal(streamID: 1, graceful: true), .closeLocal(streamID: 2, graceful: false),
            .ended(.transport(.lost))])
    }

    func testNoGoawayIsSentAfterTheRelaysGoaway() {
        // A violation seen while the relay drains ends the tunnel without a GOAWAY in answer.
        let failing = TunnelHarness.ready()
        failing.openConnected(1)
        failing.relaySends(goaway(.noError, last: 1))
        XCTAssertEqual(failing.feed(.text), [
            .closeLocal(streamID: 1, graceful: true), .closeTransport, .ended(.localGoaway(.protocolError))])

        // The operator's shutdown during the relay's drain sends none either, and keeps the relay's cause.
        let stopping = TunnelHarness.ready()
        stopping.openConnected(1)
        stopping.relaySends(goaway(.noError, last: 1))
        XCTAssertEqual(stopping.feed(.shutdown), [])
        XCTAssertEqual(stopping.relaySends(.reset(streamID: 1, code: RelayErrorCode.cancelled.rawValue)), [
            .closeLocal(streamID: 1, graceful: false), .closeTransport,
            .ended(.relayGoaway(code: RelayErrorCode.noError.rawValue))])

        // After its own GOAWAY a connector that then sees a violation does not send a second one.
        let twice = TunnelHarness.ready()
        twice.openConnected(1)
        XCTAssertEqual(twice.feed(.shutdown), [.send(goaway(.noError, last: 1))])
        XCTAssertEqual(twice.feed(.oversize), [
            .closeLocal(streamID: 1, graceful: true), .closeTransport, .ended(.localGoaway(.frameTooLarge))])
    }

    func testTheConnectorsOwnShutdownRefusesLaterStreamsAndEndsWhenIdle() {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        XCTAssertEqual(harness.feed(.shutdown), [.send(goaway(.noError, last: 1))])
        XCTAssertEqual(harness.feed(.shutdown), [], "one GOAWAY only")
        XCTAssertEqual(harness.relaySends(.open(streamID: 2, TunnelHarness.open())),
                       [.send(reset(2, .refusedStream))])
        XCTAssertEqual(harness.local(1, .failed), [
            .send(reset(1, .cancelled)), .closeLocal(streamID: 1, graceful: false), .closeTransport,
            .ended(.localGoaway(.noError))])
    }

    func testAShutdownWithNoStreamClosesAtOnce() {
        let harness = TunnelHarness.ready()
        XCTAssertEqual(harness.feed(.shutdown), [.send(goaway(.noError)), .closeTransport,
                                                 .ended(.localGoaway(.noError))])
    }

    func testATransportLossClosesEveryStream() {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        XCTAssertEqual(harness.feed(.transportEnded(.lost)),
                       [.closeLocal(streamID: 1, graceful: true), .ended(.transport(.lost))])
    }
}
