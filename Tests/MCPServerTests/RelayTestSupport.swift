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
// ABOUTME: Test doubles for the relay tunnel: an in-memory device key, a relay peer built from the codec, and a session harness.
// ABOUTME: The peer applies the relay's handshake rules, so a wrong signature is refused the way a real relay refuses it.

import CryptoKit
import Foundation
import XCTest
@testable import mirroir_mcp

/// A device key held in memory. Stands in for the stored key, so a test can
/// count signatures and model a key that fails or announces another key.
final class InMemoryDeviceKey: RelayDeviceKey, @unchecked Sendable {
    // @unchecked Sendable: `signatures` is guarded by `lock`.
    private let privateKey: P256.Signing.PrivateKey
    /// The key whose public half is announced; differs from `privateKey` to model a wrong signature.
    private let announced: P256.Signing.PublicKey
    private let lock = NSLock()
    private var signatures = 0
    var fails = false

    init(privateKey: P256.Signing.PrivateKey = .init(), announcing other: P256.Signing.PrivateKey? = nil) {
        self.privateKey = privateKey
        announced = (other ?? privateKey).publicKey
    }

    var publicKey: [UInt8] { Array(announced.x963Representation) }
    /// Stands in for a Secure Enclave key, which CI's virtual Macs do not have.
    var isInSecureEnclave: Bool { true }
    var signatureCount: Int { lock.withLock { signatures } }

    func signature(for bytes: [UInt8]) throws -> [UInt8] {
        if fails { throw CocoaError(.featureUnsupported) }
        lock.withLock { signatures += 1 }
        return Array(try privateKey.signature(for: Data(bytes)).rawRepresentation)
    }
}

/// The relay's half of the handshake, built from the codec.
struct TestRelay {
    static let hostname = "tunnel.relay.example"
    static let deviceHostname = "k7q2m4xw3nbv5hty.relay.example"
    static let token = Array("mre1_dGVzdC1vbmx5".utf8)

    /// The name the relay answers to and verifies signatures against.
    var relayHostname = TestRelay.hostname
    var nonce = [UInt8]((0..<32).map { UInt8(0xa0 + $0) })
    /// Thumbprints of enrolled keys.
    var enrolled: Set<[UInt8]> = []
    var validTokens: Set<[UInt8]> = [token]
    var limits = RelayTunnelFrame.Ready(deviceHostname: deviceHostname, maxStreams: 2, initialWindow: 16_384,
                                        pingIntervalSecs: 20, idleTimeoutSecs: 60)

    var challenge: RelayTunnelFrame { .challenge(.init(nonce: nonce, relayHostname: relayHostname)) }

    /// What the relay answers to AUTH: READY, or the GOAWAY its rules name.
    mutating func answer(hello: RelayTunnelFrame.Hello, auth: RelayTunnelFrame.Auth) -> RelayTunnelFrame {
        func goaway(_ code: RelayErrorCode) -> RelayTunnelFrame { .goaway(code: code.rawValue, lastStreamID: 0) }
        guard RelayTunnelSignature.isValidPublicKey(hello.publicKey) else { return goaway(.authFailed) }
        guard auth.enrolmentToken.isEmpty == (hello.mode == .attach) else { return goaway(.protocolError) }
        guard let signed = RelayTunnelSignature.signedBytes(
            mode: hello.mode, relayHostname: relayHostname, nonce: nonce, publicKey: hello.publicKey,
            enrolmentToken: auth.enrolmentToken),
            RelayTunnelSignature.verify(signature: auth.signature, over: signed, publicKey: hello.publicKey),
            let thumbprint = RelayTunnelSignature.thumbprint(publicKey: hello.publicKey) else {
            return goaway(.authFailed)
        }
        switch hello.mode {
        case .attach:
            return enrolled.contains(thumbprint) ? .ready(limits) : goaway(.authFailed)
        case .enrol:
            guard !enrolled.contains(thumbprint), validTokens.remove(auth.enrolmentToken) != nil else {
                return goaway(.enrolmentRejected)
            }
            enrolled.insert(thumbprint)
            return .ready(limits)
        }
    }
}

/// Drives one `RelayTunnelSession` the way a transport and a relay would,
/// passing every frame through the codec in both directions.
final class TunnelHarness {
    var session: RelayTunnelSession
    var relay = TestRelay()
    var now: TimeInterval = 1_000
    let key: InMemoryDeviceKey

    init(key: InMemoryDeviceKey = InMemoryDeviceKey(), token: [UInt8]? = nil, proxyHeader: Bool = false,
         hostname: String = TestRelay.hostname) {
        self.key = key
        session = RelayTunnelSession(
            config: .init(relayHostname: hostname, enrolmentToken: token, agent: "test/1", proxyHeader: proxyHeader),
            key: key)
    }

    @discardableResult
    func feed(_ input: RelayTunnelSession.Input, file: StaticString = #filePath, line: UInt = #line)
        -> [RelayTunnelSession.Action] {
        let actions = session.handle(input, now: now)
        for case .send(let frame) in actions {
            // Everything the connector sends must be a frame the codec accepts.
            XCTAssertNoThrow(try RelayTunnelCodec.encode(frame), "\(frame.type) must encode", file: file, line: line)
        }
        return actions
    }

    /// The relay sends `frame`: it reaches the session as the bytes of one message.
    @discardableResult
    func relaySends(_ frame: RelayTunnelFrame, file: StaticString = #filePath, line: UInt = #line)
        -> [RelayTunnelSession.Action] {
        guard let message = try? RelayTunnelCodec.encode(frame) else {
            XCTFail("the test relay sent a frame the codec refuses", file: file, line: line)
            return []
        }
        return feed(.binary(message), file: file, line: line)
    }

    @discardableResult
    func local(_ streamID: UInt32, _ event: LocalTargetEvent) -> [RelayTunnelSession.Action] {
        feed(.local(streamID: streamID, event))
    }

    @discardableResult
    func advance(_ seconds: TimeInterval) -> [RelayTunnelSession.Action] {
        now += seconds
        return feed(.tick)
    }

    /// Run the handshake against the test relay and return its last answer's actions.
    @discardableResult
    func handshake(file: StaticString = #filePath, line: UInt = #line) -> [RelayTunnelSession.Action] {
        guard case .send(.hello(let hello))? = feed(.opened).first else {
            XCTFail("the first frame must be HELLO", file: file, line: line)
            return []
        }
        guard case .send(.auth(let auth))? = relaySends(relay.challenge).first else {
            XCTFail("CHALLENGE must be answered with AUTH", file: file, line: line)
            return []
        }
        return relaySends(relay.answer(hello: hello, auth: auth))
    }

    /// A harness whose device is enrolled and whose tunnel is READY.
    static func ready(maxStreams: UInt16 = 2, initialWindow: UInt32 = 16_384, proxyHeader: Bool = false,
                      file: StaticString = #filePath, line: UInt = #line) -> TunnelHarness {
        let harness = TunnelHarness(proxyHeader: proxyHeader)
        harness.relay.limits = .init(deviceHostname: TestRelay.deviceHostname, maxStreams: maxStreams,
                                     initialWindow: initialWindow, pingIntervalSecs: 20, idleTimeoutSecs: 60)
        if let thumbprint = RelayTunnelSignature.thumbprint(publicKey: harness.key.publicKey) {
            harness.relay.enrolled.insert(thumbprint)
        }
        let actions = harness.handshake(file: file, line: line)
        XCTAssertEqual(actions, [.ready(harness.relay.limits)], file: file, line: line)
        return harness
    }

    static func open(sni: String = TestRelay.deviceHostname) -> RelayTunnelFrame.Open {
        .init(family: .ipv4, sourceAddress: [203, 0, 113, 7], destinationAddress: [198, 51, 100, 10],
              sourcePort: 51_234, destinationPort: 443, sni: sni)
    }

    /// Open stream `id` and have the local target accept it.
    @discardableResult
    func openConnected(_ id: UInt32) -> [RelayTunnelSession.Action] {
        relaySends(.open(streamID: id, Self.open()))
        return local(id, .connected)
    }
}

extension RelayTunnelSession.Action {
    /// The frame of a `send` action.
    var frame: RelayTunnelFrame? {
        if case .send(let frame) = self { return frame }
        return nil
    }
}

func goaway(_ code: RelayErrorCode, last: UInt32 = 0) -> RelayTunnelFrame {
    .goaway(code: code.rawValue, lastStreamID: last)
}

func reset(_ streamID: UInt32, _ code: RelayErrorCode) -> RelayTunnelFrame {
    .reset(streamID: streamID, code: code.rawValue)
}
