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
// ABOUTME: The system boundaries of the relay tunnel and of pairing: the device key, the two transports, the local target and time.
// ABOUTME: The tunnel's state machine sees only these, so tests drive it with an in-memory key, peer, socket and clock.

import Foundation

/// The device's P-256 signing key. The private half never leaves the
/// implementation: the Secure Enclave on a Mac that has one.
protocol RelayDeviceKey: Sendable {
    /// The public key as an uncompressed SEC 1 point: `0x04`, X, Y (65 bytes).
    var publicKey: [UInt8] { get }
    /// The ECDSA P-256 SHA-256 signature of `bytes`, as `r` then `s` (64 bytes).
    ///
    /// - Throws: when the key cannot be used.
    func signature(for bytes: [UInt8]) throws -> [UInt8]
    /// Whether the private key is in this Mac's Secure Enclave.
    var isInSecureEnclave: Bool { get }
}

/// Which of the two device keys a store holds.
enum RelayKeySlot: String, CaseIterable, Sendable {
    /// The key of the enrolment in use.
    case active
    /// A key made by `relay enroll --new-key`, kept beside the active one
    /// until the relay has accepted it.
    case candidate
}

/// Where the device keys live. Boundary: the Secure Enclave and the key files.
protocol RelayDeviceKeyStoring: Sendable {
    /// Whether this store can make a key: false on a Mac without a Secure Enclave.
    var canCreateKeys: Bool { get }
    /// The key stored in `slot`, or nil when none was made yet.
    ///
    /// - Throws: when the store cannot be read.
    func existingKey(_ slot: RelayKeySlot) throws -> (any RelayDeviceKey)?
    /// Make a key and store it durably in `slot` before returning it.
    ///
    /// - Throws: when the slot holds a key already, or the store refuses the new one.
    func createKey(_ slot: RelayKeySlot) throws -> any RelayDeviceKey
    /// Remove the key stored in `slot`, if any.
    ///
    /// - Throws: when the store refuses.
    func deleteKey(_ slot: RelayKeySlot) throws
    /// Make the candidate the active key in one step, which retires the key
    /// that was active. Nothing happens when there is no candidate.
    ///
    /// - Throws: when the store refuses.
    func promoteCandidate() throws
}

/// The stored forms of the device keys, one per slot. Boundary: the file system.
protocol RelayKeyItemStoring: Sendable {
    /// The bytes stored in `slot`, or nil when there are none.
    ///
    /// - Throws: when the stored form cannot be read or is not private.
    func read(_ slot: RelayKeySlot) throws -> Data?
    /// Store `data` in `slot`, flushed to disk before returning.
    ///
    /// - Throws: when the store refuses the write.
    func write(_ data: Data, to slot: RelayKeySlot) throws
    /// Remove what `slot` holds; no error when it is empty.
    ///
    /// - Throws: when the store refuses.
    func delete(_ slot: RelayKeySlot) throws
    /// Move the candidate's stored form to the active slot in one step,
    /// replacing what the active slot held.
    ///
    /// - Throws: when the store refuses.
    func promoteCandidate() throws
}

/// How a tunnel transport ended.
enum RelayTransportEnd: Equatable, Sendable {
    /// The connection closed or was lost after the upgrade.
    case lost
    /// TCP, TLS (other than a refusal of the relay's certificate) or DNS failed before the upgrade.
    /// A peer that asks this Mac for a client certificate, or rejects one, is among them.
    case connectFailed(String)
    /// The relay's certificate did not validate for the name dialled.
    case certificateInvalid(String)
    /// The upgrade was answered with a status other than 101.
    case httpStatus(Int)
    /// The relay answered 101 without the tunnel subprotocol.
    case subprotocolMissing
}

/// What a tunnel transport delivers, in order.
enum RelayTransportEvent: Equatable, Sendable {
    /// The WebSocket upgrade succeeded with the tunnel subprotocol.
    case opened
    /// One whole binary message.
    case binary([UInt8])
    /// A text message, which the protocol forbids.
    case text
    /// A message larger than the largest frame arrived and was not reassembled.
    case oversize
    /// The transport is over; nothing follows.
    case ended(RelayTransportEnd)
}

/// One WebSocket connection to a relay. Boundary: the network.
protocol RelayTransport: AnyObject, Sendable {
    /// Send one binary message. `completion` gets false when it could not be sent.
    func send(_ message: [UInt8], completion: @escaping @Sendable (Bool) -> Void)
    /// Send a WebSocket Close with status 1000, then close TCP.
    func close()
}

/// Opens tunnel transports.
protocol RelayTransportDialing: Sendable {
    /// Dial `endpoint` over TLS 1.3 and upgrade to the tunnel's WebSocket
    /// subprotocol. Every event, the first included, arrives through `onEvent`.
    func dial(_ endpoint: RelayEndpoint, onEvent: @escaping @Sendable (RelayTransportEvent) -> Void) -> any RelayTransport
}

/// What a local target connection reports, in order.
enum LocalTargetEvent: Equatable, Sendable {
    case connected
    case connectFailed
    /// The bytes of the one read that was asked for.
    case bytes([UInt8])
    /// The local target sent FIN.
    case end
    /// A read or write failed, or the connection was reset.
    case failed
    /// Serve gave the connection up: nothing more of its stream may be delivered. May follow any other event.
    case aborted
    /// That many bytes of earlier writes reached the socket.
    case wrote(Int)
    /// Serve admitted a request on the connection with a valid OAuth access token.
    case authenticated
}

/// One TCP connection to the local target. Boundary: the loopback network.
protocol LocalTargetConnection: AnyObject, Sendable {
    /// Read once, at most `max` bytes; the result is one `bytes`, `end` or `failed` event.
    func read(max: Int)
    /// Write `bytes` after every earlier write; a `wrote` event follows.
    func write(_ bytes: [UInt8])
    /// Shut down the write half after every earlier write.
    func shutdownWrite()
    /// Close the socket and stop reading it. When `graceful`, the writes
    /// already asked for go out first, then FIN; a socket that has not taken
    /// them within the drain time loses them. Otherwise at once.
    func close(graceful: Bool)
}

/// Opens connections to the local target, which is fixed when the connector starts.
protocol LocalTargetDialing: Sendable {
    /// Connect, write `preface` first when it is not empty (it is never
    /// reported as written), and report everything through `onEvent`.
    func connect(preface: [UInt8], onEvent: @escaping @Sendable (LocalTargetEvent) -> Void) -> any LocalTargetConnection
}

/// Something scheduled that can be called off. Whoever schedules it holds it until it
/// has run: the system's timers call off what nobody holds any more.
protocol RelayScheduled: Sendable {
    func cancel()
}

/// Time, as the tunnel sees it. Boundary: the system clock and its timers.
protocol RelayScheduling: Sendable {
    /// Seconds on a clock that never goes back.
    func now() -> TimeInterval
    /// Run `work` once, `delay` seconds from now.
    func schedule(after delay: TimeInterval, _ work: @escaping @Sendable () -> Void) -> any RelayScheduled
    /// Run `work` every `interval` seconds until cancelled.
    func repeating(every interval: TimeInterval, _ work: @escaping @Sendable () -> Void) -> any RelayScheduled
}

/// The two endpoints of a pairing, on the relay's own hostname.
enum RelayPairingPath: String, Sendable {
    /// Asks for a device code and a user code (RFC 8628 section 3.1).
    case deviceAuthorization = "/pair/device_authorization"
    /// Asks whether the user code was approved (RFC 8628 section 3.4).
    case token = "/pair/token"
}

/// One answer of a pairing endpoint, as the wire gave it.
struct RelayPairingReply: Equatable, Sendable {
    let status: Int
    /// The text of the Retry-After header, or nil. Wire text: never logged, never shown.
    let retryAfter: String?
    /// The body, or nothing when it was larger than a pairing answer can be.
    let body: Data
    /// Whether the request went out on a connection an earlier request had used.
    let reusedConnection: Bool
}

/// How one pairing request ended.
enum RelayPairingExchangeResult: Equatable, Sendable {
    case reply(RelayPairingReply)
    /// The relay's certificate did not validate for the name dialled; nothing was sent.
    case certificateInvalid(String)
    /// No answer: the connection failed, or the answer did not arrive in time.
    case failed(String)
}

/// Sends pairing requests to one relay. Boundary: the network.
protocol RelayPairingExchanging: Sendable {
    /// POST `form`, an `application/x-www-form-urlencoded` body, to `path`, and wait for
    /// the answer. No redirect is followed: a redirect is returned as the reply it is.
    func post(_ path: RelayPairingPath, form: Data) -> RelayPairingExchangeResult
    /// Close every connection. Nothing is sent afterwards.
    func close()
}
