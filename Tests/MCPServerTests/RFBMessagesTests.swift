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
// ABOUTME: Tests the RFB message layer: version negotiation, server message layouts, client message round trips and the incremental parser.
// ABOUTME: Byte layouts are written out by hand from rfbproto so a shared misreading in builder and parser cannot pass.

import XCTest
@testable import mirroir_mcp

final class RFBMessagesTests: XCTestCase {

    private func version(_ text: String) throws -> RFBProtocolVersion {
        try RFBProtocolVersion.negotiate(clientMessage: Array(text.utf8))
    }

    // MARK: - ProtocolVersion

    func testServerGreetingIsRFB38() {
        XCTAssertEqual(RFBHandshake.greeting,
                       [0x52, 0x46, 0x42, 0x20, 0x30, 0x30, 0x33, 0x2E, 0x30, 0x30, 0x38, 0x0A])
    }

    func testVersionNegotiationFollowsRFCRules() throws {
        XCTAssertEqual(try version("RFB 003.003\n"), .v3_3)
        XCTAssertEqual(try version("RFB 003.005\n"), .v3_3)
        XCTAssertEqual(try version("RFB 003.006\n"), .v3_3)
        XCTAssertEqual(try version("RFB 003.007\n"), .v3_7)
        XCTAssertEqual(try version("RFB 003.008\n"), .v3_8)
        XCTAssertEqual(try version("RFB 003.889\n"), .v3_8)
    }

    func testMalformedVersionsAreRefused() {
        for text in ["RFB 004.000\n", "RFB 003.002\n", "RFB 003.008\r", "RFX 003.008\n",
                     "RFB 0x3.008\n", "RFB 003.008", "RFB 003,008\n", "RFB 003.008\n "] {
            XCTAssertThrowsError(try version(text), text) { error in
                XCTAssertEqual(error as? RFBProtocolError, .malformedProtocolVersion)
            }
        }
    }

    // MARK: - Server messages

    func testServerInitLayout() {
        let serverInit = RFBServerInit(width: 1170, height: 2532, pixelFormat: .bgra32, name: "iPhone")
        let expected: [UInt8] = [0x04, 0x92, 0x09, 0xE4,
                                 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0,
                                 0, 0, 0, 6] + Array("iPhone".utf8)
        XCTAssertEqual(serverInit.serialized(), expected)
    }

    func testSecurityMessages() {
        XCTAssertEqual(RFBHandshakeMessage.securityTypes([.vncAuthentication]), [1, 2])
        XCTAssertEqual(RFBHandshakeMessage.securityType33(.vncAuthentication), [0, 0, 0, 2])
        XCTAssertEqual(RFBHandshakeMessage.securityResult(.ok, version: .v3_8, reason: "x"), [0, 0, 0, 0])
        XCTAssertEqual(RFBHandshakeMessage.securityResult(.failed, version: .v3_8, reason: "no"),
                       [0, 0, 0, 1, 0, 0, 0, 2, 0x6E, 0x6F])
        XCTAssertEqual(RFBHandshakeMessage.securityResult(.failed, version: .v3_7, reason: "no"), [0, 0, 0, 1])
        XCTAssertEqual(RFBHandshakeMessage.securityResult(.failed, version: .v3_3, reason: "no"), [0, 0, 0, 1])
        XCTAssertEqual(RFBHandshakeMessage.connectionFailed(version: .v3_8, reason: "no"),
                       [0, 0, 0, 0, 2, 0x6E, 0x6F])
        XCTAssertEqual(RFBHandshakeMessage.connectionFailed(version: .v3_3, reason: "no"),
                       [0, 0, 0, 0, 0, 0, 0, 2, 0x6E, 0x6F])
    }

    func testFramebufferUpdateLayout() {
        let rect = RFBEncodedRect(rect: RFBRect(x: 1, y: 2, width: 3, height: 4),
                                  encoding: RFBEncoding.hextile, payload: [0xAA])
        let pseudo = RFBEncodedRect(rect: .zero, encoding: RFBEncoding.desktopSize, payload: [])
        XCTAssertEqual(RFBServerMessage.framebufferUpdate([rect, pseudo]),
                       [0, 0, 0, 2,
                        0, 1, 0, 2, 0, 3, 0, 4, 0, 0, 0, 5, 0xAA,
                        0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0x21])
    }

    func testFramebufferUpdatesSplitPastU16Count() {
        let rect = RFBEncodedRect(rect: .zero, encoding: RFBEncoding.raw, payload: [])
        let updates = RFBServerMessage.framebufferUpdates(Array(repeating: rect, count: 65_536))
        XCTAssertEqual(updates.count, 2)
        XCTAssertEqual(Array(updates[0].prefix(4)), [0, 0, 0xFF, 0xFF])
        XCTAssertEqual(Array(updates[1].prefix(4)), [0, 0, 0, 1])
        XCTAssertEqual(RFBServerMessage.framebufferUpdates([]), [[0, 0, 0, 0]])
    }

    func testBellAndServerCutText() {
        XCTAssertEqual(RFBServerMessage.bell(), [2])
        XCTAssertEqual(RFBServerMessage.serverCutText("é\r\nb€"),
                       [3, 0, 0, 0, 0, 0, 0, 4, 0xE9, 0x0A, 0x62, 0x3F])
    }

    // MARK: - Client messages

    private let everyClientMessage: [RFBClientMessage] = [
        .setPixelFormat(RFBPixelFormat(bitsPerPixel: 16, depth: 16, bigEndian: true, trueColour: true,
                                       redMax: 31, greenMax: 63, blueMax: 31,
                                       redShift: 11, greenShift: 5, blueShift: 0)),
        .setEncodings([RFBEncoding.tight, RFBEncoding.hextile, RFBEncoding.raw, -23, -308, RFBEncoding.mirroirStatus]),
        .setEncodings([]),
        .framebufferUpdateRequest(incremental: true, rect: RFBRect(x: 10, y: 20, width: 300, height: 400)),
        .framebufferUpdateRequest(incremental: false, rect: RFBRect(x: 0, y: 0, width: 65_535, height: 1)),
        .keyEvent(down: true, keysym: 0xFFE1),
        .keyEvent(down: false, keysym: 0x0100_20AC),
        .pointerEvent(buttonMask: 0b1000_0001, x: 1169, y: 2531),
        .clientCutText("héllo\nworld"),
        .clientCutText(""),
        .setDesktopSize(width: 800, height: 600, screens: [
            RFBScreen(id: 7, rect: RFBRect(x: 0, y: 0, width: 800, height: 600), flags: 0xDEAD_BEEF),
        ]),
    ]

    func testClientMessageLayoutsMatchSpec() {
        XCTAssertEqual(RFBClientMessage.setEncodings([5, -223]).serialized(),
                       [2, 0, 0, 2, 0, 0, 0, 5, 0xFF, 0xFF, 0xFF, 0x21])
        XCTAssertEqual(RFBClientMessage.framebufferUpdateRequest(
            incremental: true, rect: RFBRect(x: 1, y: 2, width: 3, height: 4)).serialized(),
                       [3, 1, 0, 1, 0, 2, 0, 3, 0, 4])
        XCTAssertEqual(RFBClientMessage.keyEvent(down: true, keysym: 0xFF0D).serialized(),
                       [4, 1, 0, 0, 0, 0, 0xFF, 0x0D])
        XCTAssertEqual(RFBClientMessage.pointerEvent(buttonMask: 1, x: 258, y: 3).serialized(),
                       [5, 1, 1, 2, 0, 3])
        XCTAssertEqual(RFBClientMessage.clientCutText("ab").serialized(), [6, 0, 0, 0, 0, 0, 0, 2, 0x61, 0x62])
        XCTAssertEqual(RFBClientMessage.setPixelFormat(.bgra32).serialized().count, 20)
    }

    func testEveryClientMessageRoundTrips() throws {
        for message in everyClientMessage {
            var parser = RFBClientMessageParser()
            parser.append(message.serialized())
            XCTAssertEqual(try parser.next(), message)
            XCTAssertNil(try parser.next())
            XCTAssertEqual(parser.bufferedByteCount, 0)
        }
    }

    func testByteAtATimeParsingYieldsTheSameMessages() throws {
        let stream = everyClientMessage.flatMap { $0.serialized() }
        var parser = RFBClientMessageParser()
        var parsed: [RFBClientMessage] = []
        for byte in stream {
            parser.append([byte])
            while let message = try parser.next() { parsed.append(message) }
        }
        XCTAssertEqual(parsed, everyClientMessage)
    }

    func testArbitraryChunkingYieldsTheSameMessages() throws {
        let stream = everyClientMessage.flatMap { $0.serialized() }
        for chunkSize in [2, 3, 7, 13, stream.count] {
            var parser = RFBClientMessageParser()
            var parsed: [RFBClientMessage] = []
            for start in stride(from: 0, to: stream.count, by: chunkSize) {
                parser.append(stream[start..<min(stream.count, start + chunkSize)])
                while let message = try parser.next() { parsed.append(message) }
            }
            XCTAssertEqual(parsed, everyClientMessage, "chunk \(chunkSize)")
        }
    }

    func testUnknownMessageTypeIsRejected() {
        for type: UInt8 in [1, 7, 150, 248, 255] {
            var parser = RFBClientMessageParser()
            parser.append([type, 0, 0, 0])
            XCTAssertThrowsError(try parser.next()) { error in
                XCTAssertEqual(error as? RFBProtocolError, .unknownClientMessage(type: type))
            }
        }
    }

    func testOversizedCutTextIsRejectedBeforeItsPayloadArrives() {
        var parser = RFBClientMessageParser()
        parser.append([6, 0, 0, 0, 0x00, 0x10, 0x00, 0x01])
        XCTAssertThrowsError(try parser.next()) { error in
            XCTAssertEqual(error as? RFBProtocolError, .oversizedMessage(
                type: 6, length: RFBClientMessageParser.maxCutTextLength + 1,
                limit: RFBClientMessageParser.maxCutTextLength))
        }
    }

    func testExtendedClipboardLengthIsRejected() {
        var parser = RFBClientMessageParser()
        parser.append([6, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xF0, 0, 0, 0, 0])
        XCTAssertThrowsError(try parser.next())
    }

    func testOversizedEncodingListIsRejected() {
        var parser = RFBClientMessageParser()
        parser.append([2, 0, 0xFF, 0xFF])
        XCTAssertThrowsError(try parser.next()) { error in
            XCTAssertEqual(error as? RFBProtocolError, .oversizedMessage(
                type: 2, length: 65_535, limit: RFBClientMessageParser.maxEncodings))
        }
    }

    func testIncompleteMessageWaitsForMoreBytes() throws {
        var parser = RFBClientMessageParser()
        parser.append([3, 1, 0, 0, 0, 0, 0, 10, 0])
        XCTAssertNil(try parser.next())
        XCTAssertEqual(parser.bufferedByteCount, 9)
        parser.append([20])
        XCTAssertEqual(try parser.next(), .framebufferUpdateRequest(
            incremental: true, rect: RFBRect(x: 0, y: 0, width: 10, height: 20)))
    }

    func testLatin1CutTextDecodesEveryByte() throws {
        var parser = RFBClientMessageParser()
        parser.append([6, 0, 0, 0, 0, 0, 0, 3, 0x41, 0xE9, 0xFF])
        XCTAssertEqual(try parser.next(), .clientCutText("Aéÿ"))
    }

    func testRectClipping() {
        let rect = RFBRect(x: 100, y: 50, width: 100, height: 100)
        XCTAssertEqual(rect.clipped(toWidth: 150, height: 120), RFBRect(x: 100, y: 50, width: 50, height: 70))
        XCTAssertNil(rect.clipped(toWidth: 100, height: 300))
        XCTAssertNil(RFBRect(x: 0, y: 0, width: 0, height: 5).clipped(toWidth: 10, height: 10))
    }
}
