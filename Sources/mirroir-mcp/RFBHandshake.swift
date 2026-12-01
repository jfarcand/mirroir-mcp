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
// ABOUTME: The server side of the RFB handshake as a pure state machine: feed client bytes, get the reply bytes and the outcome.
// ABOUTME: Offers exactly one security type per path (VNC Authentication or mirroir's token type); None can never be negotiated.

import Foundation

/// How a connection proves itself, chosen by the listener that accepted it.
/// There is deliberately no unauthenticated case.
enum RFBAuthMode: Sendable {
    /// Native VNC clients: VNC Authentication with this password.
    case vncPassword(String)
    /// The browser client: the serve token was already checked during the
    /// WebSocket upgrade, so RFB offers only `RFBSecurityType.mirroirToken`.
    case preAuthenticatedToken

    /// The one security type this mode offers.
    var securityType: RFBSecurityType {
        switch self {
        case .vncPassword: return .vncAuthentication
        case .preAuthenticatedToken: return .mirroirToken
        }
    }
}

/// What a finished handshake hands to the session.
struct RFBSessionStart: Equatable, Sendable {
    /// The negotiated protocol version.
    let version: RFBProtocolVersion
    /// The security type that authenticated the client.
    let securityType: RFBSecurityType
    /// ClientInit's shared-flag: true when other clients may stay connected.
    let shared: Bool
    /// Bytes that arrived after ClientInit: clients pipeline SetPixelFormat
    /// and SetEncodings behind it, so these go to the message parser first.
    let leftover: [UInt8]
}

/// Where the handshake stands.
enum RFBHandshakeState: Equatable, Sendable {
    /// Waiting for the client's 12-byte ProtocolVersion.
    case awaitingVersion
    /// Waiting for the client's 1-byte security type choice (3.7 and 3.8).
    case awaitingSecurityChoice(RFBProtocolVersion)
    /// Waiting for the 16-byte VNC Authentication response.
    case awaitingAuthResponse(RFBProtocolVersion)
    /// Waiting for the 1-byte ClientInit.
    case awaitingClientInit(RFBProtocolVersion, RFBSecurityType)
    /// ServerInit sent; the session owns the connection from here.
    case established
    /// Refused; the reply carries what the client should read before the close.
    case failed(reason: String)
}

/// The result of feeding bytes to the handshake.
struct RFBHandshakeOutput: Equatable, Sendable {
    /// Bytes to send to the client, in order. May be empty.
    var reply: [UInt8] = []
    /// Set when the handshake finished. On `.failed` the owner sends `reply`
    /// and then closes the connection.
    var outcome: RFBHandshakeOutcome?
}

/// How a handshake finished.
enum RFBHandshakeOutcome: Equatable, Sendable {
    /// Authenticated and initialised; the session starts.
    case established(RFBSessionStart)
    /// Refused for `reason`.
    case failed(reason: String)
}

/// The server half of the RFB handshake (RFC 6143 7.1-7.3).
///
/// Usage: send `greeting` when the connection opens, then pass every received
/// chunk to `receive` until it reports an outcome. The machine does no I/O and
/// buffers partial input, so chunk boundaries never matter.
struct RFBHandshake {
    /// The ServerInit sent once ClientInit arrives. The owner may update it
    /// (for a resize) at any point before that.
    var serverInit: RFBServerInit
    /// Current state.
    private(set) var state: RFBHandshakeState = .awaitingVersion

    private let auth: RFBAuthMode
    private let challenge: [UInt8]
    private var buffer: [UInt8] = []

    /// A handshake with a fresh random challenge.
    init(auth: RFBAuthMode, serverInit: RFBServerInit) throws {
        try self.init(auth: auth, serverInit: serverInit, challenge: RFBVNCAuth.makeChallenge())
    }

    /// A handshake with a given challenge, so a transcript is reproducible.
    /// Throws for a challenge that is not 16 bytes and for an empty password.
    init(auth: RFBAuthMode, serverInit: RFBServerInit, challenge: [UInt8]) throws {
        if case .vncPassword(let password) = auth, password.isEmpty {
            throw RFBVNCAuthError.emptyPassword
        }
        guard challenge.count == RFBVNCAuth.challengeLength else {
            throw RFBVNCAuthError.wrongLength(challenge.count)
        }
        self.auth = auth
        self.serverInit = serverInit
        self.challenge = challenge
    }

    /// The server's ProtocolVersion, sent first: the highest version offered.
    static let greeting = RFBProtocolVersion.v3_8.message

    /// Feed received bytes; returns what to send and whether the handshake ended.
    mutating func receive<Bytes: Sequence>(_ bytes: Bytes) -> RFBHandshakeOutput where Bytes.Element == UInt8 {
        var output = RFBHandshakeOutput()
        switch state {
        case .established, .failed:
            return output
        default:
            break
        }
        buffer.append(contentsOf: bytes)
        while output.outcome == nil, let needed = bytesNeeded, buffer.count >= needed {
            let message = Array(buffer.prefix(needed))
            buffer.removeFirst(needed)
            step(message, into: &output)
        }
        return output
    }

    /// Bytes the current state consumes, or nil once finished.
    private var bytesNeeded: Int? {
        switch state {
        case .awaitingVersion: return RFBProtocolVersion.wireLength
        case .awaitingSecurityChoice, .awaitingClientInit: return 1
        case .awaitingAuthResponse: return RFBVNCAuth.challengeLength
        case .established, .failed: return nil
        }
    }

    private mutating func step(_ message: [UInt8], into output: inout RFBHandshakeOutput) {
        switch state {
        case .awaitingVersion:
            handleVersion(message, into: &output)
        case .awaitingSecurityChoice(let version):
            handleSecurityChoice(message[0], version: version, into: &output)
        case .awaitingAuthResponse(let version):
            handleAuthResponse(message, version: version, into: &output)
        case .awaitingClientInit(let version, let type):
            output.reply.append(contentsOf: serverInit.serialized())
            state = .established
            output.outcome = .established(RFBSessionStart(
                version: version, securityType: type, shared: message[0] != 0, leftover: buffer))
            buffer = []
        case .established, .failed:
            break
        }
    }

    private mutating func handleVersion(_ message: [UInt8], into output: inout RFBHandshakeOutput) {
        let version: RFBProtocolVersion
        do {
            version = try RFBProtocolVersion.negotiate(clientMessage: message)
        } catch {
            // The client's format is unknown, so no reason can be framed for it.
            fail("malformed ProtocolVersion", into: &output)
            return
        }
        let offered = auth.securityType
        if version == .v3_3 {
            // RFB 3.3 lets the server send only types 0, 1 or 2.
            guard offered == .vncAuthentication else {
                let reason = "this endpoint requires RFB 3.7 or later"
                output.reply.append(contentsOf: RFBHandshakeMessage.connectionFailed(version: version, reason: reason))
                fail(reason, into: &output)
                return
            }
            output.reply.append(contentsOf: RFBHandshakeMessage.securityType33(offered))
            output.reply.append(contentsOf: challenge)
            state = .awaitingAuthResponse(version)
            return
        }
        output.reply.append(contentsOf: RFBHandshakeMessage.securityTypes([offered]))
        state = .awaitingSecurityChoice(version)
    }

    private mutating func handleSecurityChoice(_ choice: UInt8, version: RFBProtocolVersion,
                                               into output: inout RFBHandshakeOutput) {
        let offered = auth.securityType
        guard choice == offered.rawValue else {
            let reason = "security type \(choice) is not offered; this server requires type \(offered.rawValue)"
            output.reply.append(contentsOf: RFBHandshakeMessage.securityResult(.failed, version: version, reason: reason))
            fail(reason, into: &output)
            return
        }
        switch offered {
        case .vncAuthentication:
            output.reply.append(contentsOf: challenge)
            state = .awaitingAuthResponse(version)
        case .mirroirToken:
            output.reply.append(contentsOf: RFBHandshakeMessage.securityResult(.ok, version: version, reason: ""))
            state = .awaitingClientInit(version, offered)
        case .invalid:
            fail("no security type configured", into: &output)
        }
    }

    private mutating func handleAuthResponse(_ response: [UInt8], version: RFBProtocolVersion,
                                             into output: inout RFBHandshakeOutput) {
        guard case .vncPassword(let password) = auth,
              (try? RFBVNCAuth.verify(response: response, challenge: challenge, password: password)) == true else {
            let reason = "authentication failed"
            output.reply.append(contentsOf: RFBHandshakeMessage.securityResult(.failed, version: version, reason: reason))
            fail(reason, into: &output)
            return
        }
        output.reply.append(contentsOf: RFBHandshakeMessage.securityResult(.ok, version: version, reason: ""))
        state = .awaitingClientInit(version, .vncAuthentication)
    }

    private mutating func fail(_ reason: String, into output: inout RFBHandshakeOutput) {
        state = .failed(reason: reason)
        output.outcome = .failed(reason: reason)
        buffer = []
    }
}
