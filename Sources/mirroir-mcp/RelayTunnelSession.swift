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
// ABOUTME: The connector's side of one relay tunnel as a state machine without I/O: handshake, keepalive, GOAWAY, errors.
// ABOUTME: Messages, socket events and clock ticks go in; frames to send and socket actions come out. Streams are in RelayTunnelStreams.

import Foundation

/// Why a tunnel is over.
enum RelayTunnelEnd: Equatable, Sendable {
    /// The relay sent GOAWAY with this code.
    case relayGoaway(code: UInt16)
    /// This side sent GOAWAY with this code: a violation it detected, a
    /// timeout, or `noError` for its own planned shutdown.
    case localGoaway(RelayErrorCode)
    /// The device key could not sign.
    case keyFailed
    /// The transport ended with no GOAWAY.
    case transport(RelayTransportEnd)
}

/// One tunnel, from the WebSocket upgrade to its end.
struct RelayTunnelSession {

    /// What the connector was started with.
    struct Config {
        /// The lowercased relay hostname that was dialled and validated in TLS.
        let relayHostname: String
        /// The enrolment token to present; nil attaches an enrolled device.
        let enrolmentToken: [UInt8]?
        /// Software name and version for HELLO.
        let agent: String
        /// Whether each local connection starts with a PROXY protocol v2 header.
        let proxyHeader: Bool
    }

    enum Input {
        /// The WebSocket upgrade succeeded.
        case opened
        /// One whole binary message.
        case binary([UInt8])
        /// A text message.
        case text
        /// A message too large to be a frame.
        case oversize
        /// Time passed; `now` says how much.
        case tick
        /// An event of the local connection of a stream.
        case local(streamID: UInt32, LocalTargetEvent)
        /// The operator asks for a planned shutdown.
        case shutdown
        /// The transport is over.
        case transportEnded(RelayTransportEnd)
        /// A frame other than DATA, CLOSE, PING or PONG found the queue for the relay full.
        case sendQueueFull
    }

    enum Action: Equatable {
        case send(RelayTunnelFrame)
        /// Send nothing of the stream that still waits, and RESET it ahead of every other frame. When it is not
        /// `live`, the relay needs a RESET only if something was waiting.
        case cut(streamID: UInt32, live: Bool)
        /// Close the WebSocket with status 1000, after the frames already handed over.
        case closeTransport
        /// The handshake succeeded.
        case ready(RelayTunnelFrame.Ready)
        case connectLocal(streamID: UInt32, preface: [UInt8])
        /// Read once from the stream's local connection, at most `max` bytes.
        case readLocal(streamID: UInt32, max: Int)
        case writeLocal(streamID: UInt32, [UInt8])
        case shutdownLocalWrite(streamID: UInt32)
        case closeLocal(streamID: UInt32, graceful: Bool)
        /// The tunnel is over; nothing follows.
        case ended(RelayTunnelEnd)
    }

    enum Phase: Equatable {
        case connecting
        case awaitingChallenge
        case awaitingReady
        case ready
        case ended
    }

    let config: Config
    let key: any RelayDeviceKey
    private(set) var phase: Phase = .connecting
    /// Whether AUTH went out: an ENROL that ends after it may have enrolled the key.
    private(set) var authSent = false
    /// When READY arrived.
    private(set) var readyAt: TimeInterval?
    /// The limits and hostname of READY.
    private(set) var ready: RelayTunnelFrame.Ready?
    private var openedAt: TimeInterval = 0
    private var lastReceived: TimeInterval = 0
    private var lastPingSent: TimeInterval?
    private var pingCounter: UInt64 = 0
    /// Set by a GOAWAY(NO_ERROR) in either direction: when the tunnel closes even if streams remain.
    private var drainDeadline: TimeInterval?
    private var drainEnd: RelayTunnelEnd?
    var sentGoaway = false
    var receivedGoaway = false
    var streams: [UInt32: Stream] = [:]
    var highestOpenID: UInt32 = 0

    init(config: Config, key: any RelayDeviceKey) {
        self.config = config
        self.key = key
    }

    /// Advance the tunnel by one input at time `now`, and return what to do, in order.
    mutating func handle(_ input: Input, now: TimeInterval) -> [Action] {
        guard phase != .ended else { return [] }
        var actions: [Action] = []
        switch input {
        case .opened:
            guard phase == .connecting else { break }
            openedAt = now
            lastReceived = now
            phase = .awaitingChallenge
            let mode: RelayTunnelFrame.Mode = config.enrolmentToken == nil ? .attach : .enrol
            actions.append(.send(.hello(.init(mode: mode, publicKey: key.publicKey, agent: config.agent))))
        case .binary(let message):
            receive(message, now: now, into: &actions)
        case .text:
            fail(.protocolError, into: &actions)
        case .oversize:
            fail(.frameTooLarge, into: &actions)
        case .tick:
            tick(now: now, into: &actions)
        case .local(let streamID, let event):
            handleLocal(event, streamID: streamID, now: now, into: &actions)
            finishDrainIfIdle(into: &actions)
        case .shutdown:
            shutdown(now: now, into: &actions)
        case .transportEnded(let end):
            closeStreams(into: &actions)
            finish(.transport(end), into: &actions)
        case .sendQueueFull:
            fail(.internalError, into: &actions)
        }
        return actions
    }

    // MARK: - Receiving

    private mutating func receive(_ message: [UInt8], now: TimeInterval, into actions: inout [Action]) {
        let frame: RelayTunnelFrame
        do {
            frame = try RelayTunnelCodec.decode(message)
        } catch let failure as RelayDecodeFailure {
            return fail(failure.code, into: &actions)
        } catch {
            return fail(.internalError, into: &actions)
        }
        lastReceived = now
        if case .goaway(let code, _) = frame { return receiveGoaway(code, now: now, into: &actions) }
        switch phase {
        case .awaitingChallenge:
            guard case .challenge(let challenge) = frame else { return fail(.protocolError, into: &actions) }
            answer(challenge, into: &actions)
        case .awaitingReady:
            guard case .ready(let limits) = frame else { return fail(.protocolError, into: &actions) }
            ready = limits
            readyAt = now
            phase = .ready
            actions.append(.ready(limits))
        case .ready:
            receiveAfterReady(frame, now: now, into: &actions)
            finishDrainIfIdle(into: &actions)
        case .connecting, .ended:
            fail(.protocolError, into: &actions)
        }
    }

    /// Sign the challenge, but only for the name that was dialled.
    private mutating func answer(_ challenge: RelayTunnelFrame.Challenge, into actions: inout [Action]) {
        guard challenge.relayHostname == config.relayHostname else { return fail(.protocolError, into: &actions) }
        let token = config.enrolmentToken ?? []
        guard let signed = RelayTunnelSignature.signedBytes(
            mode: config.enrolmentToken == nil ? .attach : .enrol, relayHostname: challenge.relayHostname,
            nonce: challenge.nonce, publicKey: key.publicKey, enrolmentToken: token),
            let signature = try? key.signature(for: signed) else {
            actions.append(.send(.goaway(code: RelayErrorCode.internalError.rawValue, lastStreamID: 0)))
            actions.append(.closeTransport)
            return finish(.keyFailed, into: &actions)
        }
        authSent = true
        phase = .awaitingReady
        actions.append(.send(.auth(.init(signature: signature, enrolmentToken: token))))
    }

    private mutating func receiveAfterReady(_ frame: RelayTunnelFrame, now: TimeInterval,
                                            into actions: inout [Action]) {
        switch frame {
        case .hello, .challenge, .auth, .ready, .authenticated:
            fail(.protocolError, into: &actions)
        case .ping(let opaque):
            actions.append(.send(.pong(opaque)))
        case .pong, .goaway:
            break
        case .open(let streamID, let open):
            receiveOpen(open, streamID: streamID, now: now, into: &actions)
        case .data, .window, .close, .reset:
            receiveStreamFrame(frame, into: &actions)
        }
    }

    private mutating func receiveGoaway(_ code: UInt16, now: TimeInterval, into actions: inout [Action]) {
        guard !receivedGoaway else { return }
        receivedGoaway = true
        let end = RelayTunnelEnd.relayGoaway(code: code)
        guard code == RelayErrorCode.noError.rawValue, !streams.isEmpty else {
            closeStreams(into: &actions)
            actions.append(.closeTransport)
            return finish(end, into: &actions)
        }
        if drainDeadline == nil { drainDeadline = now + RelayTunnelLimits.drainTimeout }
        drainEnd = end
    }

    // MARK: - Time

    private mutating func tick(now: TimeInterval, into actions: inout [Action]) {
        switch phase {
        case .awaitingChallenge, .awaitingReady:
            if now - openedAt >= RelayTunnelLimits.handshakeTimeout { fail(.handshakeTimeout, into: &actions) }
        case .ready:
            guard let ready else { return }
            if now - lastReceived >= TimeInterval(ready.idleTimeoutSecs) {
                return fail(.idleTimeout, into: &actions)
            }
            if let deadline = drainDeadline, now >= deadline, let end = drainEnd {
                closeStreams(into: &actions)
                actions.append(.closeTransport)
                return finish(end, into: &actions)
            }
            expireConnects(now: now, into: &actions)
            finishDrainIfIdle(into: &actions)
            guard phase == .ready else { return }
            let quietSince = max(lastReceived, lastPingSent ?? lastReceived)
            if now - quietSince >= TimeInterval(ready.pingIntervalSecs) {
                lastPingSent = now
                pingCounter += 1
                actions.append(.send(.ping(RelayTunnelCodec.bigEndian(pingCounter))))
            }
        case .connecting, .ended:
            break
        }
    }

    // MARK: - Ending

    private mutating func shutdown(now: TimeInterval, into actions: inout [Action]) {
        guard !sentGoaway else { return }
        sentGoaway = true
        // A relay that said GOAWAY first is draining already: its GOAWAY is not answered with another.
        if phase != .connecting, !receivedGoaway {
            actions.append(.send(.goaway(code: RelayErrorCode.noError.rawValue, lastStreamID: highestOpenID)))
        }
        // A relay that is draining too keeps its own, earlier deadline and cause.
        if drainDeadline == nil { drainDeadline = now + RelayTunnelLimits.drainTimeout }
        if drainEnd == nil { drainEnd = .localGoaway(.noError) }
        if phase != .ready {
            actions.append(.closeTransport)
            return finish(.localGoaway(.noError), into: &actions)
        }
        finishDrainIfIdle(into: &actions)
    }

    /// A tunnel error: GOAWAY with `code`, every stream closed, the tunnel over.
    /// A tunnel sends one GOAWAY at most, and none after the relay's own.
    mutating func fail(_ code: RelayErrorCode, into actions: inout [Action]) {
        if !sentGoaway, !receivedGoaway {
            sentGoaway = true
            actions.append(.send(.goaway(code: code.rawValue, lastStreamID: highestOpenID)))
        }
        closeStreams(into: &actions)
        actions.append(.closeTransport)
        finish(.localGoaway(code), into: &actions)
    }

    /// Close a draining tunnel once its last stream is gone.
    private mutating func finishDrainIfIdle(into actions: inout [Action]) {
        guard phase == .ready, streams.isEmpty, let end = drainEnd else { return }
        actions.append(.closeTransport)
        finish(end, into: &actions)
    }

    /// The tunnel is over. Each socket stops being read, takes the bytes
    /// already received for it, then closes; a stream whose local connection
    /// was never established has no socket to write them to.
    private mutating func closeStreams(into actions: inout [Action]) {
        for streamID in streams.keys.sorted() {
            actions.append(.closeLocal(streamID: streamID, graceful: streams[streamID]?.connected ?? false))
        }
        streams.removeAll()
    }

    private mutating func finish(_ end: RelayTunnelEnd, into actions: inout [Action]) {
        guard phase != .ended else { return }
        phase = .ended
        actions.append(.ended(end))
    }
}
