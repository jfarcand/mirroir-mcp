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
// ABOUTME: Codec rules the golden fixtures do not carry: an encoder never writes a frame the decoder rejects, and the PROXY v2 parser.
// ABOUTME: The fixtures themselves are run by RelayTunnelFixtureTests.

import XCTest
@testable import mirroir_mcp

final class RelayTunnelCodecTests: XCTestCase {

    private let key = InMemoryDeviceKey().publicKey

    func testTheEncoderRefusesFramesTheDecodingRulesReject() {
        let nonce = [UInt8](repeating: 1, count: 32)
        let signature = [UInt8](repeating: 2, count: 64)
        let refused: [RelayTunnelFrame] = [
            .hello(.init(mode: .attach, publicKey: key, agent: String(repeating: "a", count: 65))),
            .hello(.init(mode: .attach, publicKey: key, agent: "caf\u{e9}")),
            .hello(.init(mode: .attach, publicKey: [0x02] + key.dropFirst(), agent: "")),
            .hello(.init(mode: .attach, publicKey: Array(key.dropLast()), agent: "")),
            .challenge(.init(nonce: nonce, relayHostname: "Tunnel.relay.example")),
            .challenge(.init(nonce: Array(nonce.dropLast()), relayHostname: "tunnel.relay.example")),
            .challenge(.init(nonce: nonce, relayHostname: String(repeating: "a.", count: 150) + "a")),
            .auth(.init(signature: signature, enrolmentToken: [UInt8](repeating: 3, count: 256))),
            .auth(.init(signature: Array(signature.dropLast()), enrolmentToken: [])),
            .ready(.init(deviceHostname: "single", maxStreams: 1, initialWindow: 16_384, pingIntervalSecs: 5,
                         idleTimeoutSecs: 6)),
            .ready(.init(deviceHostname: "a.example", maxStreams: 0, initialWindow: 16_384, pingIntervalSecs: 5,
                         idleTimeoutSecs: 6)),
            .ready(.init(deviceHostname: "a.example", maxStreams: 1, initialWindow: 16_384, pingIntervalSecs: 5,
                         idleTimeoutSecs: 5)),
            .open(streamID: 0, TunnelHarness.open()),
            .open(streamID: 1, .init(family: .ipv4, sourceAddress: [1, 2, 3], destinationAddress: [1, 2, 3, 4],
                                     sourcePort: 1, destinationPort: 2, sni: "a.example")),
            .data(streamID: 1, []),
            .data(streamID: 0, [1]),
            .data(streamID: 1, [UInt8](repeating: 0, count: 16_385)),
            .window(streamID: 1, increment: 0),
            .window(streamID: 1, increment: 2_147_483_648),
            .close(streamID: 0),
            .authenticated(streamID: 0),
            .ping([1, 2, 3]),
            .pong([UInt8](repeating: 0, count: 9)),
        ]
        for frame in refused {
            XCTAssertThrowsError(try RelayTunnelCodec.encode(frame), "\(frame)") {
                XCTAssertEqual($0 as? RelayEncodeFailure, RelayEncodeFailure(type: frame.type))
            }
        }
    }

    func testUnknownErrorCodesEncodeUnchangedAndActAsInternalError() throws {
        let frame = RelayTunnelFrame.goaway(code: 0xbeef, lastStreamID: 3)
        XCTAssertEqual(try RelayTunnelCodec.decode(try RelayTunnelCodec.encode(frame)), frame)
        XCTAssertEqual(RelayErrorCode(wire: 0xbeef), .internalError)
        XCTAssertEqual(RelayErrorCode(wire: 0x000f), .rateLimited)
        XCTAssertEqual(Set(RelayErrorCode.allCases.map(\.rawValue)), Set(0...0x0f))
        XCTAssertEqual(Set(RelayFrameType.allCases.map(\.rawValue)), Set(1...0x0d))
    }

    func testHostnames() {
        for valid in ["a", "a.b", "tunnel.relay.example", "x-1.example", "0.example",
                      String(repeating: "a", count: 63) + ".example"] {
            XCTAssertTrue(RelayHostname.isValid(valid), valid)
        }
        for invalid in ["", ".", "a.", ".a", "a..b", "-a.example", "a-.example", "A.example", "a_b.example",
                        "caf\u{e9}.example", String(repeating: "a", count: 64) + ".example",
                        String(repeating: "a.", count: 127)] {
            XCTAssertFalse(RelayHostname.isValid(invalid), invalid)
        }
        XCTAssertTrue(RelayHostname.isValid(Array("a.b".utf8), minimumLabels: 2))
        XCTAssertFalse(RelayHostname.isValid(Array("ab".utf8), minimumLabels: 2))
    }

    // MARK: - PROXY protocol v2 parser

    private func header() throws -> [UInt8] {
        try RelayFixtures.load("proxy-v2/tcp4").bytes
    }

    func testTheParserWaitsForAWholeHeader() throws {
        let header = try header()
        for length in 0..<header.count {
            XCTAssertNil(try ProxyProtocolV2.parse(Array(header[..<length])), "\(length) bytes")
        }
        XCTAssertEqual(try ProxyProtocolV2.parse(header)?.length, header.count)
    }

    func testTheParserSkipsTLVBytes() throws {
        var header = try header()
        let tlv: [UInt8] = [0x01, 0x00, 0x02, 0x68, 0x32]
        header[15] += UInt8(tlv.count)
        let parsed = try XCTUnwrap(try ProxyProtocolV2.parse(header + tlv + [0x16]))
        XCTAssertEqual(parsed.length, header.count + tlv.count, "the stream starts after the TLV bytes")
        XCTAssertEqual(parsed.addresses?.sourceAddress, [203, 0, 113, 7])
        XCTAssertEqual(parsed.addresses?.destinationPort, 443)
    }

    func testALocalHeaderStatesNoAddresses() throws {
        let local = ProxyProtocolV2.signature + [ProxyProtocolV2.localCommand, 0x00, 0x00, 0x00]
        XCTAssertEqual(try ProxyProtocolV2.parse(local + [0x16]), .init(addresses: nil, length: 16))
    }

    func testTheParserRefusesWhatIsNotAHeader() throws {
        let header = try header()
        XCTAssertThrowsError(try ProxyProtocolV2.parse([0x16, 0x03, 0x01])) {
            XCTAssertEqual($0 as? ProxyProtocolV2.ParseError, .badSignature)
        }
        var version = header
        version[12] = 0x11
        XCTAssertThrowsError(try ProxyProtocolV2.parse(version)) {
            XCTAssertEqual($0 as? ProxyProtocolV2.ParseError, .unsupportedCommand(0x11))
        }
        var datagram = header
        datagram[13] = 0x12
        XCTAssertThrowsError(try ProxyProtocolV2.parse(datagram)) {
            XCTAssertEqual($0 as? ProxyProtocolV2.ParseError, .unsupportedFamily(0x12))
        }
        var long = header
        long[14] = 0x02
        long[15] = 0x09
        XCTAssertThrowsError(try ProxyProtocolV2.parse(long)) {
            XCTAssertEqual($0 as? ProxyProtocolV2.ParseError, .tooLong(537))
        }
        var short = Array(header[..<24])
        short[15] = 0x08
        XCTAssertThrowsError(try ProxyProtocolV2.parse(short)) {
            XCTAssertEqual($0 as? ProxyProtocolV2.ParseError, .addressBlockTooShort(8))
        }
        var longest = header
        longest[14] = 0x02
        longest[15] = 0x08
        longest += [UInt8](repeating: 0, count: 536 - header.count)
        XCTAssertEqual(try ProxyProtocolV2.parse(longest)?.length, 536, "536 bytes is the longest header read")
    }
}
