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
// ABOUTME: Runs the relay tunnel codec against every golden fixture: valid frames, invalid messages, signatures, PROXY headers.
// ABOUTME: A fixture file that belongs to no case these tests run fails the suite, so a new fixture cannot go untested.

import CryptoKit
import XCTest
@testable import mirroir_mcp

final class RelayTunnelFixtureTests: XCTestCase {

    /// Cases the tests below ran, by name, so the last check can prove none was left out.
    private func exercised(_ run: (inout Set<String>) throws -> Void) rethrows -> Set<String> {
        var names: Set<String> = []
        try run(&names)
        return names
    }

    // MARK: - Valid frames

    private func checkValidFrames(_ seen: inout Set<String>) throws {
        for fixture in try RelayFixtures.cases(in: "frames/valid") {
            seen.insert(fixture.name)
            XCTAssertEqual(fixture.bool("valid"), true, fixture.name)
            let frame = try RelayTunnelCodec.decode(fixture.bytes)
            let described = try XCTUnwrap(fixture.json["frame"] as? [String: Any], fixture.name)
            let fields = try XCTUnwrap(described["fields"] as? [String: Any], fixture.name)
            XCTAssertEqual((described["version"] as? NSNumber)?.uint8Value, RelayTunnelLimits.version, fixture.name)
            XCTAssertEqual((described["type_code"] as? NSNumber)?.uint8Value, frame.type.rawValue, fixture.name)
            XCTAssertEqual((described["stream_id"] as? NSNumber)?.uint32Value, frame.streamID, fixture.name)
            XCTAssertEqual((described["payload_length"] as? NSNumber)?.intValue,
                           fixture.bytes.count - RelayTunnelLimits.headerSize, fixture.name)
            XCTAssertEqual(described["type"] as? String, Self.typeName(frame.type), fixture.name)
            XCTAssertEqual(Self.describe(frame), Self.normalized(fields), fixture.name)
            XCTAssertEqual(try RelayTunnelCodec.encode(frame), fixture.bytes, "\(fixture.name) re-encodes")
            XCTAssertTrue(["connector", "relay", "either"].contains(fixture.string("sender") ?? ""), fixture.name)
        }
    }

    func testEveryValidFrameDecodesToItsFieldsAndEncodesBack() throws {
        let seen = try exercised(checkValidFrames)
        XCTAssertGreaterThanOrEqual(seen.count, 29)
    }

    private static func typeName(_ type: RelayFrameType) -> String {
        String(describing: type).uppercased()
    }

    /// The JSON's fields as strings, so numbers and text compare alike.
    private static func normalized(_ fields: [String: Any]) -> [String: String] {
        fields.mapValues { value in
            if value is NSNull { return "null" }
            if let number = value as? NSNumber { return number.stringValue }
            return String(describing: value)
        }
    }

    /// The decoded frame in the JSON's own field names.
    private static func describe(_ frame: RelayTunnelFrame) -> [String: String] {
        switch frame {
        case .hello(let hello):
            return ["mode": hello.mode == .attach ? "ATTACH" : "ENROL", "mode_code": "\(hello.mode.rawValue)",
                    "public_key_hex": RelayFixtures.hex(hello.publicKey), "agent": hello.agent]
        case .challenge(let challenge):
            return ["nonce_hex": RelayFixtures.hex(challenge.nonce), "relay_hostname": challenge.relayHostname]
        case .auth(let auth):
            return ["signature_hex": RelayFixtures.hex(auth.signature),
                    "enrolment_token_hex": RelayFixtures.hex(auth.enrolmentToken)]
        case .ready(let ready):
            return ["device_hostname": ready.deviceHostname, "max_streams": "\(ready.maxStreams)",
                    "initial_window": "\(ready.initialWindow)", "ping_interval_secs": "\(ready.pingIntervalSecs)",
                    "idle_timeout_secs": "\(ready.idleTimeoutSecs)"]
        case .open(_, let open):
            return ["family": open.family == .ipv4 ? "TCP4" : "TCP6", "family_code": "\(open.family.rawValue)",
                    "source_address": RelayFixtures.addressText(open.sourceAddress) ?? "?",
                    "destination_address": RelayFixtures.addressText(open.destinationAddress) ?? "?",
                    "source_port": "\(open.sourcePort)", "destination_port": "\(open.destinationPort)",
                    "sni": open.sni]
        case .data(_, let bytes):
            guard bytes.count > 64 else { return ["data_hex": RelayFixtures.hex(bytes)] }
            return ["data_length": "\(bytes.count)",
                    "data_sha256": RelayFixtures.hex(Array(SHA256.hash(data: Data(bytes))))]
        case .window(_, let increment):
            return ["increment": "\(increment)"]
        case .close, .authenticated:
            return [:]
        case .reset(_, let code):
            return describe(code: code)
        case .ping(let opaque), .pong(let opaque):
            return ["opaque_hex": RelayFixtures.hex(opaque)]
        case .goaway(let code, let lastStreamID):
            return describe(code: code).merging(["last_stream_id": "\(lastStreamID)"]) { first, _ in first }
        }
    }

    private static func describe(code: UInt16) -> [String: String] {
        guard let known = RelayErrorCode(rawValue: code) else {
            return ["error": "null", "error_code": "\(code)", "treated_as": RelayErrorCode(wire: code).name]
        }
        return ["error": known.name, "error_code": "\(code)"]
    }

    // MARK: - Invalid messages

    private func checkInvalidMessages(_ seen: inout Set<String>) throws {
        var rules: Set<Int> = []
        for fixture in try RelayFixtures.cases(in: "frames/invalid") {
            seen.insert(fixture.name)
            XCTAssertEqual(fixture.bool("valid"), false, fixture.name)
            XCTAssertThrowsError(try RelayTunnelCodec.decode(fixture.bytes), fixture.name) { error in
                let failure = error as? RelayDecodeFailure
                XCTAssertEqual(failure?.code.rawValue, fixture.int("error_code").map(UInt16.init), fixture.name)
                XCTAssertEqual(failure?.code.name, fixture.string("error"), fixture.name)
                XCTAssertEqual(failure?.rule, fixture.int("decode_rule"), fixture.name)
                if let rule = failure?.rule { rules.insert(rule) }
            }
        }
        XCTAssertEqual(rules, Set(1...7), "at least one message for each decoding rule")
    }

    func testEveryInvalidMessageIsRejectedWithItsErrorAndRule() throws {
        let seen = try exercised(checkInvalidMessages)
        XCTAssertGreaterThanOrEqual(seen.count, 59)
    }

    // MARK: - Signature

    private func checkSignatures(_ seen: inout Set<String>) throws {
        for fixture in try RelayFixtures.cases(in: "signature") {
            seen.insert(fixture.name)
            let publicKey = try XCTUnwrap(fixture.string("public_key_x963_hex").flatMap(RelayFixtures.bytes(hex:)))
            let nonce = try XCTUnwrap(fixture.string("nonce_hex").flatMap(RelayFixtures.bytes(hex:)))
            let signature = try XCTUnwrap(fixture.string("signature_hex").flatMap(RelayFixtures.bytes(hex:)))
            let mode = try XCTUnwrap(fixture.int("mode_code").flatMap { RelayTunnelFrame.Mode(rawValue: UInt8($0)) })
            let token = Array(try XCTUnwrap(fixture.string("enrolment_token_ascii")).utf8)

            XCTAssertEqual(RelayTunnelSignature.thumbprintInput(publicKey: publicKey),
                           fixture.string("jwk_thumbprint_input"), fixture.name)
            let thumbprint = try XCTUnwrap(RelayTunnelSignature.thumbprint(publicKey: publicKey))
            XCTAssertEqual(RelayFixtures.hex(thumbprint), fixture.string("jwk_thumbprint_sha256_hex"), fixture.name)
            XCTAssertEqual(OAuthSecret.base64URL(thumbprint), fixture.string("jwk_thumbprint_base64url"), fixture.name)
            XCTAssertEqual(RelayFixtures.hex(RelayTunnelSignature.context), fixture.string("context_hex"), fixture.name)

            let signed = try XCTUnwrap(RelayTunnelSignature.signedBytes(
                mode: mode, relayHostname: try XCTUnwrap(fixture.string("relay_hostname")), nonce: nonce,
                publicKey: publicKey, enrolmentToken: token))
            XCTAssertEqual(signed, fixture.bytes, "\(fixture.name): signed bytes")
            XCTAssertEqual(signed.count, fixture.int("signed_bytes_length"), fixture.name)
            XCTAssertEqual(RelayFixtures.hex(Array(SHA256.hash(data: Data(signed)))),
                           fixture.string("signed_bytes_sha256_hex"), fixture.name)
            XCTAssertEqual(RelayTunnelSignature.verify(signature: signature, over: signed, publicKey: publicKey),
                           try XCTUnwrap(fixture.bool("signature_valid")), "\(fixture.name): verdict")

            // CryptoKit signs with a random nonce: its signature differs from the fixture's and must still verify.
            let scalar = try XCTUnwrap(fixture.string("private_key_d_hex").flatMap(RelayFixtures.bytes(hex:)))
            let key = try P256.Signing.PrivateKey(rawRepresentation: Data(scalar))
            XCTAssertEqual(Array(key.publicKey.x963Representation), publicKey, fixture.name)
            let own = Array(try key.signature(for: Data(signed)).rawRepresentation)
            XCTAssertTrue(RelayTunnelSignature.verify(signature: own, over: signed, publicKey: publicKey), fixture.name)
        }
    }

    func testEverySignatureVectorBuildsTheSameBytesAndVerdict() throws {
        let seen = try exercised(checkSignatures)
        XCTAssertGreaterThanOrEqual(seen.count, 7)
    }

    // MARK: - PROXY protocol v2

    private func checkProxyHeaders(_ seen: inout Set<String>) throws {
        for fixture in try RelayFixtures.cases(in: "proxy-v2") {
            seen.insert(fixture.name)
            let openFixture = try RelayFixtures.load(try XCTUnwrap(fixture.string("open_fixture")))
            guard case .open(_, let open) = try RelayTunnelCodec.decode(openFixture.bytes) else {
                return XCTFail("\(fixture.name): open_fixture is not an OPEN")
            }
            XCTAssertEqual(ProxyProtocolV2.header(for: open), fixture.bytes, fixture.name)
            XCTAssertEqual(fixture.bytes.count, fixture.int("total_length"), fixture.name)

            let parsed = try XCTUnwrap(try ProxyProtocolV2.parse(fixture.bytes + [0x16, 0x03]), fixture.name)
            XCTAssertEqual(parsed.length, fixture.bytes.count, fixture.name)
            let addresses = try XCTUnwrap(parsed.addresses, fixture.name)
            XCTAssertEqual(addresses.family, open.family, fixture.name)
            XCTAssertEqual(RelayFixtures.addressText(addresses.sourceAddress), fixture.string("source_address"))
            XCTAssertEqual(RelayFixtures.addressText(addresses.destinationAddress),
                           fixture.string("destination_address"))
            XCTAssertEqual(Int(addresses.sourcePort), fixture.int("source_port"), fixture.name)
            XCTAssertEqual(Int(addresses.destinationPort), fixture.int("destination_port"), fixture.name)
            XCTAssertEqual(RelayFixtures.hex(ProxyProtocolV2.signature), fixture.string("signature_hex"))
        }
    }

    func testEveryProxyHeaderIsWrittenForItsOpenFrameAndParsesBack() throws {
        let seen = try exercised(checkProxyHeaders)
        XCTAssertGreaterThanOrEqual(seen.count, 2)
    }

    // MARK: - Coverage

    /// Every file under the fixture root is the README or one half of a case
    /// the checks above ran.
    func testNoFixtureIsLeftWithoutATest() throws {
        var seen: Set<String> = []
        try checkValidFrames(&seen)
        try checkInvalidMessages(&seen)
        try checkSignatures(&seen)
        try checkProxyHeaders(&seen)
        let files = RelayFixtures.allFiles().filter { $0 != "README.md" }
        XCTAssertGreaterThan(files.count, 180, "the fixtures were not found")
        for file in files {
            let name = (file as NSString).deletingPathExtension
            XCTAssertTrue(["hex", "json"].contains((file as NSString).pathExtension), "\(file): not a fixture file")
            XCTAssertTrue(seen.contains(name), "\(file) belongs to no case a test runs")
        }
        XCTAssertEqual(files.count, 2 * seen.count, "each case is exactly one .hex and one .json")
    }
}
