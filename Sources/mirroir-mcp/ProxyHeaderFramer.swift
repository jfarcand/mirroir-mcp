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
// ABOUTME: Reads the PROXY protocol v2 header the relay tunnel writes in front of each stream it hands to the public listener.
// ABOUTME: Only a loopback connection the tunnel itself made may carry one; from anyone else a header is a refused connection.

import Foundation
import Network

/// The loopback connections serve's relay tunnel made to its public
/// listener, and the client address each one's PROXY header stated.
///
/// The tunnel names a connection by its source address and port before it
/// writes the header; the listener trusts a header only on a connection from
/// exactly there. Both ends are in this process, so no other program on the
/// Mac can make the listener believe an address.
final class RelayedPeers: @unchecked Sendable {
    // @unchecked Sendable: every property is guarded by `lock`.

    /// Where a loopback connection comes from. IPv4 and IPv6 loopback have
    /// separate ports, so the family is part of it: the same port number on
    /// the other family belongs to another program.
    struct Source: Hashable, Sendable {
        enum Family: Sendable { case ipv4, ipv6 }
        let family: Family
        let port: UInt16

        /// The source of `endpoint`, or nil when it is not a loopback address.
        /// An IPv4 peer of a dual-stack listener arrives IPv4-mapped, and is IPv4.
        init?(_ endpoint: NWEndpoint?) {
            guard case .hostPort(let host, let port)? = endpoint else { return nil }
            switch host {
            case .ipv4(let address) where address.isLoopback:
                family = .ipv4
            case .ipv6(let address) where address.asIPv4?.isLoopback == true:
                family = .ipv4
            case .ipv6(let address) where address.isLoopback:
                family = .ipv6
            default:
                return nil
            }
            self.port = port.rawValue
        }
    }

    private let lock = NSLock()
    private struct Announced {
        /// Runs when a request on the connection proves an access token.
        let authenticated: @Sendable () -> Void
        /// Drops the tunnel's stream, with everything of it still waiting to leave.
        let abort: @Sendable () -> Void
    }

    private var announced: [Source: Announced] = [:]
    private var stated: [Source: PeerAddress] = [:]

    /// The tunnel is about to write a header from `source`. `onAuthenticated`
    /// runs each time the listener admits a request on that connection with
    /// a valid OAuth access token, on the listener's queue. `onAbort` drops the stream at once.
    func announce(_ source: Source, onAuthenticated: @escaping @Sendable () -> Void,
                  onAbort: @escaping @Sendable () -> Void = {}) {
        lock.withLock { announced[source] = Announced(authenticated: onAuthenticated, abort: onAbort) }
    }

    /// What drops the tunnel's stream behind the connection from `endpoint`, or
    /// nil when the tunnel did not make it. To be asked while the connection is
    /// open and kept: later, the same port may belong to another stream.
    func abort(for endpoint: NWEndpoint) -> (@Sendable () -> Void)? {
        guard let source = Source(endpoint) else { return nil }
        return lock.withLock { announced[source]?.abort }
    }

    /// Whether the tunnel announced a header from `source`.
    func isAnnounced(_ source: Source) -> Bool {
        lock.withLock { announced[source] != nil }
    }

    /// A request on the connection from `source` proved an access token: tell
    /// the tunnel that made it. Nothing happens for a source it did not announce.
    func authenticated(_ source: Source) {
        lock.withLock { announced[source]?.authenticated }?()
    }

    /// Where the listener reports an authenticated request on the connection
    /// from `endpoint`: this tunnel's stream for a loopback source, nowhere otherwise.
    func authenticationReport(for endpoint: NWEndpoint) -> HTTPAuthenticationReport {
        guard let source = Source(endpoint) else { return .ignored }
        return HTTPAuthenticationReport { [self] in authenticated(source) }
    }

    /// How many of the tunnel's connections are announced and not yet closed.
    var announcedCount: Int {
        lock.withLock { announced.count }
    }

    /// The header from `source` stated `address`.
    func record(_ address: PeerAddress, from source: Source) {
        lock.withLock { stated[source] = address }
    }

    /// The client behind the loopback connection from `source`, when its header stated one.
    func client(behind source: Source) -> PeerAddress? {
        lock.withLock { stated[source] }
    }

    /// The tunnel's connection from `source` is closed: the port may serve another program.
    func forget(_ source: Source) {
        lock.withLock {
            announced[source] = nil
            stated[source] = nil
        }
    }

    /// The source address of a header, as the listener names a peer.
    static func peer(of addresses: ProxyProtocolV2.Addresses) -> PeerAddress? {
        let data = Data(addresses.sourceAddress)
        switch addresses.family {
        case .ipv4:
            return IPv4Address(data).map { PeerAddress(host: "\($0)") }
        case .ipv6:
            guard let address = IPv6Address(data) else { return nil }
            return PeerAddress(host: address.asIPv4.map { "\($0)" } ?? "\(address)")
        }
    }
}

/// Sits under TLS on the public listener when serve holds a relay tunnel.
/// It looks at the first bytes of each connection, takes the PROXY header
/// off a connection the tunnel announced, and lets every other connection
/// through untouched.
final class ProxyHeaderFramer: NWProtocolFramerImplementation {

    static let label = "mirroir-proxy-header"
    static let definition = NWProtocolFramer.Definition(implementation: ProxyHeaderFramer.self)
    /// The key of the `RelayedPeers` in the framer's options.
    static let peersKey = "peers"
    /// Most bytes handed to TLS in one step.
    private static let deliveryChunkBytes = 64 * 1024

    /// What the first bytes of a connection are.
    enum Verdict: Equatable {
        /// Too few bytes to tell.
        case needMore
        /// No header and none expected: the bytes go to TLS as they are.
        case passThrough
        /// The tunnel's header; the stream starts after it.
        case header(ProxyProtocolV2.Header)
        /// A header from a connection that may not send one, or a tunnel connection without a valid one.
        case refuse
    }

    /// Options that put the framer under TLS, reporting to `peers`.
    static func options(peers: RelayedPeers) -> NWProtocolFramer.Options {
        let options = NWProtocolFramer.Options(definition: definition)
        options[peersKey] = peers
        return options
    }

    /// Judge the first bytes of a connection.
    ///
    /// - Parameter fromTunnel: Whether the connection comes from a loopback
    ///   address and port the tunnel announced.
    static func judge(_ bytes: [UInt8], fromTunnel: Bool) -> Verdict {
        guard !bytes.isEmpty else { return .needMore }
        guard fromTunnel else {
            // A TLS record never starts like the header's signature, so one byte tells.
            return bytes[0] == ProxyProtocolV2.signature[0] ? .refuse : .passThrough
        }
        do {
            guard let header = try ProxyProtocolV2.parse(bytes) else { return .needMore }
            return .header(header)
        } catch {
            return .refuse
        }
    }

    private var decided = false

    init(framer: NWProtocolFramer.Instance) {}

    func start(framer: NWProtocolFramer.Instance) -> NWProtocolFramer.StartResult {
        // TLS above starts only once the first bytes are judged.
        return .willMarkReady
    }

    func handleInput(framer: NWProtocolFramer.Instance) -> Int {
        if !decided {
            guard judgeFirstBytes(framer) else { return 0 }
        }
        deliverBuffered(framer)
        return 0
    }

    /// Judge the connection by its first bytes. True once the stream may go up to TLS.
    private func judgeFirstBytes(_ framer: NWProtocolFramer.Instance) -> Bool {
        let peers = framer.options[Self.peersKey] as? RelayedPeers
        let source = RelayedPeers.Source(framer.remote)
        let fromTunnel = source.map { peers?.isAnnounced($0) ?? false } ?? false
        var verdict = Verdict.needMore
        _ = framer.parseInput(minimumIncompleteLength: 1, maximumLength: ProxyProtocolV2.maxSize) { buffer, _ in
            guard let buffer, !buffer.isEmpty else { return 0 }
            verdict = Self.judge([UInt8](buffer), fromTunnel: fromTunnel)
            if case .header(let header) = verdict { return header.length }
            return 0
        }
        switch verdict {
        case .needMore:
            return false
        case .refuse:
            decided = true
            framer.markFailed(error: .posix(.ECONNREFUSED))
            return false
        case .header(let header):
            if let source, let addresses = header.addresses, let peer = RelayedPeers.peer(of: addresses) {
                peers?.record(peer, from: source)
            }
        case .passThrough:
            break
        }
        decided = true
        framer.markReady()
        framer.passThroughOutput()
        return true
    }

    /// Hand every byte that has arrived to TLS, untouched. The bytes that came
    /// with the first ones are already here, so they are handed up, not waited for.
    private func deliverBuffered(_ framer: NWProtocolFramer.Instance) {
        while true {
            var available = 0
            _ = framer.parseInput(minimumIncompleteLength: 1, maximumLength: Self.deliveryChunkBytes) { buffer, _ in
                available = buffer?.count ?? 0
                return 0
            }
            guard available > 0,
                  framer.deliverInputNoCopy(length: available, message: NWProtocolFramer.Message(definition: Self.definition),
                                            isComplete: false) else { return }
        }
    }

    func handleOutput(framer: NWProtocolFramer.Instance, message: NWProtocolFramer.Message, messageLength: Int,
                      isComplete: Bool) {
        // Nothing is written before the first bytes are judged; afterwards output passes through.
        try? framer.writeOutputNoCopy(length: messageLength)
    }

    func wakeup(framer: NWProtocolFramer.Instance) {}

    func stop(framer: NWProtocolFramer.Instance) -> Bool { true }

    func cleanup(framer: NWProtocolFramer.Instance) {}
}
