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
// ABOUTME: Tests for the server-side WebSocket framing against RFC 6455's own examples and its refusal rules.
// ABOUTME: Accept key, masked frames split anywhere, fragmentation, control frames, and frames a server must refuse.

import XCTest
@testable import mirroir_mcp

final class WebSocketFramingTests: XCTestCase {

    /// A client frame: FIN, `opcode`, masked with `mask`.
    private func clientFrame(opcode: UInt8, payload: [UInt8], fin: Bool = true,
                             mask: [UInt8] = [0x37, 0xFA, 0x21, 0x3D]) -> [UInt8] {
        var out: [UInt8] = [(fin ? 0x80 : 0) | opcode]
        if payload.count < 126 {
            out.append(0x80 | UInt8(payload.count))
        } else {
            out.append(0x80 | 126)
            out.append(UInt8(payload.count >> 8))
            out.append(UInt8(payload.count & 0xFF))
        }
        out.append(contentsOf: mask)
        out.append(contentsOf: payload.enumerated().map { $0.element ^ mask[$0.offset & 3] })
        return out
    }

    func testAcceptKeyMatchesTheRFCExample() {
        // RFC 6455 section 1.3.
        XCTAssertEqual(WebSocketFraming.acceptKey(for: "dGhlIHNhbXBsZSBub25jZQ=="), "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
        XCTAssertTrue(WebSocketFraming.isValidKey("dGhlIHNhbXBsZSBub25jZQ=="))
        XCTAssertFalse(WebSocketFraming.isValidKey("c2hvcnQ="))
    }

    func testTheRFCMaskedExampleUnmasks() throws {
        // RFC 6455 section 5.7: a single-frame masked "Hello", sent here as binary.
        var parser = WebSocketFrameParser()
        parser.append([0x82, 0x85, 0x37, 0xFA, 0x21, 0x3D, 0x7F, 0x9F, 0x4D, 0x51, 0x58])
        XCTAssertEqual(try parser.next(), .binary(Array("Hello".utf8)))
        XCTAssertNil(try parser.next())
    }

    func testAFrameSplitIntoSingleBytesParsesTheSame() throws {
        let payload = (0..<300).map { UInt8($0 & 0xFF) }
        var parser = WebSocketFrameParser()
        var messages: [WebSocketMessage] = []
        for byte in clientFrame(opcode: WebSocketFraming.Opcode.binary, payload: payload) {
            parser.append([byte])
            if let message = try parser.next() { messages.append(message) }
        }
        XCTAssertEqual(messages, [.binary(payload)])
    }

    func testFragmentsReassembleAroundAPing() throws {
        var parser = WebSocketFrameParser()
        parser.append(clientFrame(opcode: WebSocketFraming.Opcode.binary, payload: [1, 2], fin: false))
        parser.append(clientFrame(opcode: WebSocketFraming.Opcode.ping, payload: [9]))
        parser.append(clientFrame(opcode: WebSocketFraming.Opcode.continuation, payload: [3]))
        XCTAssertEqual(try parser.next(), .ping([9]))
        XCTAssertEqual(try parser.next(), .binary([1, 2, 3]))
    }

    func testCloseCarriesItsCode() throws {
        var parser = WebSocketFrameParser()
        parser.append(clientFrame(opcode: WebSocketFraming.Opcode.close, payload: [0x03, 0xE8]))
        XCTAssertEqual(try parser.next(), .close(code: 1000))
    }

    func testAnUnmaskedClientFrameIsRefused() {
        var parser = WebSocketFrameParser()
        parser.append([0x82, 0x01, 0x00])
        XCTAssertThrowsError(try parser.next()) { XCTAssertEqual($0 as? WebSocketError, .unmaskedClientFrame) }
    }

    func testTextIsRefusedAsUnsupportedData() {
        var parser = WebSocketFrameParser()
        parser.append(clientFrame(opcode: WebSocketFraming.Opcode.text, payload: Array("RFB".utf8)))
        XCTAssertThrowsError(try parser.next()) {
            XCTAssertEqual($0 as? WebSocketError, .textMessage)
            XCTAssertEqual(($0 as? WebSocketError)?.closeCode, WebSocketFraming.CloseCode.unsupportedData)
        }
    }

    func testAnOversizedMessageIsRefusedBeforeItsPayloadArrives() {
        var parser = WebSocketFrameParser(maxMessageBytes: 100)
        // 0xFE: the mask bit (0x80) with length code 126, a 16-bit length follows.
        parser.append([0x82, 0xFE, 0x01, 0x00])
        XCTAssertThrowsError(try parser.next()) { XCTAssertEqual($0 as? WebSocketError, .messageTooLarge(256)) }
    }

    func testAFragmentedPingIsRefused() {
        var parser = WebSocketFrameParser()
        parser.append(clientFrame(opcode: WebSocketFraming.Opcode.ping, payload: [], fin: false))
        XCTAssertThrowsError(try parser.next()) { XCTAssertEqual($0 as? WebSocketError, .malformedControlFrame) }
    }

    func testServerFramesAreUnmaskedWithTheShortestLength() {
        XCTAssertEqual(WebSocketFraming.binary([1, 2]), [0x82, 0x02, 1, 2])
        let medium = WebSocketFraming.binary([UInt8](repeating: 7, count: 200))
        XCTAssertEqual(Array(medium.prefix(4)), [0x82, 126, 0x00, 200])
        let large = WebSocketFraming.binary([UInt8](repeating: 7, count: 70_000))
        XCTAssertEqual(Array(large.prefix(10)), [0x82, 127, 0, 0, 0, 0, 0, 0x01, 0x11, 0x70])
        XCTAssertEqual(large.count, 10 + 70_000)
        XCTAssertEqual(WebSocketFraming.close(code: 1000), [0x88, 0x02, 0x03, 0xE8])
    }
}
