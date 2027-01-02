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
// ABOUTME: The streams of a relay tunnel: one per client TCP connection, each with its states and its credit in both directions.
// ABOUTME: A stream never holds more than the initial window per direction, and reads its local socket only while it has credit.

import Foundation

extension RelayTunnelSession {

    /// A live stream. A stream that reaches Closed is removed, which retires its id.
    struct Stream {
        enum State {
            case open
            /// This side sent CLOSE.
            case halfClosedLocal
            /// The relay sent CLOSE.
            case halfClosedRemote
        }

        var state: State = .open
        /// Whether the local target accepted the connection.
        var connected = false
        /// When a connection still not accepted is given up.
        var connectDeadline: TimeInterval
        /// Bytes this side may still send.
        var sendCredit: Int
        /// Bytes the relay may still send: granted and not seen spent.
        var receiveCredit: Int
        /// DATA that arrived before the local target accepted, in order.
        var heldBeforeConnect: [[UInt8]] = []
        /// Bytes received and not yet written to the local socket.
        var heldBytes = 0
        /// Bytes written to the local socket whose credit was not returned yet.
        var unreturned = 0
        /// Whether one local read is in flight.
        var reading = false
        /// A CLOSE that arrived before the local target accepted.
        var closeAfterConnect = false
        /// AUTHENTICATED went out: the relay is told once per stream.
        var authenticated = false
    }

    // MARK: - Frames from the relay

    mutating func receiveOpen(_ open: RelayTunnelFrame.Open, streamID: UInt32, now: TimeInterval,
                              into actions: inout [Action]) {
        guard streamID > highestOpenID else { return fail(.protocolError, into: &actions) }
        highestOpenID = streamID
        guard let ready, open.sni == ready.deviceHostname, streams.count < Self.streamsAccepted(under: ready),
              !sentGoaway, !receivedGoaway else {
            actions.append(.send(.reset(streamID: streamID, code: RelayErrorCode.refusedStream.rawValue)))
            return
        }
        let window = Int(ready.initialWindow)
        streams[streamID] = Stream(connectDeadline: now + RelayTunnelLimits.localConnectTimeout,
                                   sendCredit: window, receiveCredit: window)
        let preface = config.proxyHeader ? ProxyProtocolV2.header(for: open) : []
        actions.append(.connectLocal(streamID: streamID, preface: preface))
    }

    /// A DATA, WINDOW, CLOSE or RESET frame.
    mutating func receiveStreamFrame(_ frame: RelayTunnelFrame, into actions: inout [Action]) {
        let streamID = frame.streamID
        guard streamID <= highestOpenID else { return fail(.protocolError, into: &actions) }
        // A retired id: the frame crossed a RESET or a CLOSE on the wire.
        guard var stream = streams[streamID] else { return }
        switch frame {
        case .data(_, let bytes):
            guard stream.state != .halfClosedRemote else {
                return reset(streamID, .protocolError, into: &actions)
            }
            guard bytes.count <= stream.receiveCredit else {
                return reset(streamID, .flowControlError, into: &actions)
            }
            stream.receiveCredit -= bytes.count
            stream.heldBytes += bytes.count
            if stream.connected {
                actions.append(.writeLocal(streamID: streamID, bytes))
            } else {
                stream.heldBeforeConnect.append(bytes)
            }
            streams[streamID] = stream
        case .window(_, let increment):
            guard let ready, stream.sendCredit + Int(increment) <= Int(ready.initialWindow) else {
                return reset(streamID, .flowControlError, into: &actions)
            }
            stream.sendCredit += Int(increment)
            streams[streamID] = stream
            readIfPossible(streamID, into: &actions)
        case .close:
            switch stream.state {
            case .open:
                stream.state = .halfClosedRemote
                if stream.connected {
                    actions.append(.shutdownLocalWrite(streamID: streamID))
                } else {
                    stream.closeAfterConnect = true
                }
                streams[streamID] = stream
            case .halfClosedLocal:
                streams[streamID] = nil
                actions.append(.closeLocal(streamID: streamID, graceful: true))
            case .halfClosedRemote:
                reset(streamID, .protocolError, into: &actions)
            }
        case .reset:
            streams[streamID] = nil
            actions.append(.closeLocal(streamID: streamID, graceful: false))
        case .hello, .challenge, .auth, .ready, .open, .ping, .pong, .goaway, .authenticated:
            break
        }
    }

    // MARK: - Events of the local socket

    mutating func handleLocal(_ event: LocalTargetEvent, streamID: UInt32, now: TimeInterval,
                              into actions: inout [Action]) {
        if case .aborted = event {
            let wasLive = streams.removeValue(forKey: streamID) != nil
            actions.append(.cut(streamID: streamID, live: wasLive))
            if wasLive { actions.append(.closeLocal(streamID: streamID, graceful: false)) }
            return
        }
        // An event for a stream already Closed: its socket is being closed.
        guard var stream = streams[streamID] else { return }
        switch event {
        case .connected:
            guard !stream.connected else { return }
            stream.connected = true
            for bytes in stream.heldBeforeConnect {
                actions.append(.writeLocal(streamID: streamID, bytes))
            }
            stream.heldBeforeConnect = []
            if stream.closeAfterConnect { actions.append(.shutdownLocalWrite(streamID: streamID)) }
            streams[streamID] = stream
            readIfPossible(streamID, into: &actions)
        case .connectFailed:
            reset(streamID, stream.connected ? .cancelled : .connectFailed, into: &actions)
        case .bytes(let bytes):
            stream.reading = false
            guard stream.state != .halfClosedLocal, !bytes.isEmpty, bytes.count <= stream.sendCredit,
                  bytes.count <= RelayTunnelLimits.maxPayload else {
                return reset(streamID, .internalError, into: &actions)
            }
            stream.sendCredit -= bytes.count
            streams[streamID] = stream
            actions.append(.send(.data(streamID: streamID, bytes)))
            readIfPossible(streamID, into: &actions)
        case .end:
            stream.reading = false
            guard stream.state != .halfClosedLocal else { return }
            actions.append(.send(.close(streamID: streamID)))
            if stream.state == .halfClosedRemote {
                streams[streamID] = nil
                actions.append(.closeLocal(streamID: streamID, graceful: true))
            } else {
                stream.state = .halfClosedLocal
                streams[streamID] = stream
            }
        case .failed:
            // Behind what the stream already sent: a refusal written just before still arrives.
            reset(streamID, .cancelled, into: &actions)
        case .aborted:
            break
        case .authenticated:
            // Like WINDOW, it may go out in every state but Closed, after this side's CLOSE too.
            guard stream.connected, !stream.authenticated else { return }
            stream.authenticated = true
            streams[streamID] = stream
            actions.append(.send(.authenticated(streamID: streamID)))
        case .wrote(let count):
            stream.heldBytes -= count
            stream.unreturned += count
            // Credit goes back only for bytes the socket took: at half a window, or when nothing is held.
            if let ready, stream.unreturned > 0,
               stream.heldBytes <= 0 || stream.unreturned * 2 >= Int(ready.initialWindow) {
                actions.append(.send(.window(streamID: streamID, increment: UInt32(stream.unreturned))))
                stream.receiveCredit += stream.unreturned
                stream.unreturned = 0
            }
            streams[streamID] = stream
        }
    }

    /// Give up the connections the local target did not accept in time.
    mutating func expireConnects(now: TimeInterval, into actions: inout [Action]) {
        for streamID in streams.keys.sorted() {
            guard let stream = streams[streamID], !stream.connected, now >= stream.connectDeadline else { continue }
            reset(streamID, .connectFailed, into: &actions)
        }
    }

    // MARK: - Helpers

    /// The streams this Mac keeps open at once under `ready`: its `max_streams`, cut so
    /// that the bytes the relay may send ahead on all of them, `initial_window` each, stay
    /// within `RelayTunnelLimits.maxReceiveBuffer`. A stream past it is refused like one
    /// past `max_streams`, and the tunnel goes on.
    static func streamsAccepted(under ready: RelayTunnelFrame.Ready) -> Int {
        let withinBudget = RelayTunnelLimits.maxReceiveBuffer / max(Int(ready.initialWindow), 1)
        return max(1, min(Int(ready.maxStreams), withinBudget))
    }

    /// Ask for one local read when the stream may send and has credit for it.
    private mutating func readIfPossible(_ streamID: UInt32, into actions: inout [Action]) {
        guard var stream = streams[streamID], stream.connected, !stream.reading,
              stream.state != .halfClosedLocal, stream.sendCredit > 0 else { return }
        stream.reading = true
        streams[streamID] = stream
        actions.append(.readLocal(streamID: streamID, max: min(RelayTunnelLimits.maxPayload, stream.sendCredit)))
    }

    /// A stream error: RESET with `code`, the local socket closed, the tunnel kept.
    private mutating func reset(_ streamID: UInt32, _ code: RelayErrorCode, into actions: inout [Action]) {
        streams[streamID] = nil
        actions.append(.send(.reset(streamID: streamID, code: code.rawValue)))
        actions.append(.closeLocal(streamID: streamID, graceful: false))
    }
}
