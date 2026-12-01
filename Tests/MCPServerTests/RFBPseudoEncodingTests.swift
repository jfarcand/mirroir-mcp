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
// ABOUTME: Tests encoding numbers, SetEncodings capability parsing and the wire layout of every pseudo-rectangle and the Open H.264 rect.
// ABOUTME: Expected bytes are written out from rfbproto's tables, headers included.

import XCTest
@testable import mirroir_mcp

final class RFBPseudoEncodingTests: XCTestCase {

    private func wire(_ rect: RFBEncodedRect) -> [UInt8] {
        var out: [UInt8] = []
        rect.append(to: &out)
        return out
    }

    func testEncodingNumbersMatchRfbproto() {
        XCTAssertEqual(RFBEncoding.raw, 0)
        XCTAssertEqual(RFBEncoding.hextile, 5)
        XCTAssertEqual(RFBEncoding.tight, 7)
        XCTAssertEqual(RFBEncoding.openH264, 50)
        XCTAssertEqual(RFBEncoding.jpegQualityHighest, -23)
        XCTAssertEqual(RFBEncoding.jpegQualityLowest, -32)
        XCTAssertEqual(RFBEncoding.desktopSize, -223)
        XCTAssertEqual(RFBEncoding.lastRect, -224)
        XCTAssertEqual(RFBEncoding.desktopName, -307)
        XCTAssertEqual(RFBEncoding.extendedDesktopSize, -308)
        XCTAssertEqual(Array(withUnsafeBytes(of: RFBEncoding.mirroirStatus.bigEndian) { Array($0) }),
                       Array("mirs".utf8))
        XCTAssertEqual(RFBSecurityType.mirroirToken.rawValue, 77)
    }

    func testCapabilitiesFromSetEncodings() {
        let caps = RFBClientCapabilities(encodings: [
            RFBEncoding.openH264, RFBEncoding.tight, RFBEncoding.hextile, RFBEncoding.raw, -26, -30,
            RFBEncoding.desktopSize, RFBEncoding.extendedDesktopSize, RFBEncoding.desktopName,
            RFBEncoding.lastRect, RFBEncoding.mirroirStatus, 16, -239,
        ])
        XCTAssertEqual(caps.pixelEncodings, [RFBEncoding.tight, RFBEncoding.hextile, RFBEncoding.raw])
        XCTAssertEqual(caps.preferredPixelEncoding, RFBEncoding.tight)
        XCTAssertEqual(caps.jpegQuality, 6)
        XCTAssertTrue(caps.openH264 && caps.desktopSize && caps.extendedDesktopSize && caps.desktopName
                      && caps.lastRect && caps.mirroirStatus && caps.acceptsResize)
    }

    func testTightNeedsAJPEGQualityLevel() {
        let caps = RFBClientCapabilities(encodings: [RFBEncoding.tight, RFBEncoding.hextile])
        XCTAssertNil(caps.jpegQuality)
        XCTAssertEqual(caps.preferredPixelEncoding, RFBEncoding.hextile)
        XCTAssertEqual(RFBClientCapabilities(encodings: [-23]).jpegQuality, 9)
        XCTAssertEqual(RFBClientCapabilities(encodings: [-32]).jpegQuality, 0)
        XCTAssertNil(RFBClientCapabilities(encodings: [-22, -33]).jpegQuality)
    }

    func testDefaultCapabilitiesAreRawOnly() {
        let caps = RFBClientCapabilities()
        XCTAssertEqual(caps.preferredPixelEncoding, RFBEncoding.raw)
        XCTAssertFalse(caps.acceptsResize || caps.mirroirStatus || caps.openH264)
    }

    func testDesktopSizeLayout() {
        XCTAssertEqual(wire(RFBPseudoRect.desktopSize(width: 844, height: 390)),
                       [0, 0, 0, 0, 0x03, 0x4C, 0x01, 0x86, 0xFF, 0xFF, 0xFF, 0x21])
    }

    func testExtendedDesktopSizeLayout() {
        let rect = RFBPseudoRect.extendedDesktopSize(
            reason: .server, status: .noError, width: 390, height: 844,
            screens: RFBPseudoRect.singleScreen(width: 390, height: 844))
        XCTAssertEqual(wire(rect), [0, 0, 0, 0, 0x01, 0x86, 0x03, 0x4C, 0xFF, 0xFF, 0xFE, 0xCC,
                                    1, 0, 0, 0,
                                    0, 0, 0, 0, 0, 0, 0, 0, 0x01, 0x86, 0x03, 0x4C, 0, 0, 0, 0])
    }

    func testDesktopSizeRefusalIsReasonOneStatusOne() {
        let rect = RFBPseudoRect.desktopSizeRefusal(width: 10, height: 20)
        XCTAssertEqual(rect.rect.x, 1)
        XCTAssertEqual(rect.rect.y, 1)
        XCTAssertEqual(rect.encoding, RFBEncoding.extendedDesktopSize)
    }

    func testResizePrefersTheExtendedForm() {
        let both = RFBClientCapabilities(encodings: [RFBEncoding.desktopSize, RFBEncoding.extendedDesktopSize])
        XCTAssertEqual(RFBPseudoRect.resize(for: both, width: 1, height: 2)?.encoding, RFBEncoding.extendedDesktopSize)
        let plain = RFBClientCapabilities(encodings: [RFBEncoding.desktopSize])
        XCTAssertEqual(RFBPseudoRect.resize(for: plain, width: 1, height: 2)?.encoding, RFBEncoding.desktopSize)
        XCTAssertNil(RFBPseudoRect.resize(for: RFBClientCapabilities(), width: 1, height: 2))
    }

    func testDesktopNameLayout() {
        XCTAssertEqual(wire(RFBPseudoRect.desktopName("iPhone — agent")),
                       [0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF, 0xFE, 0xCD, 0, 0, 0, 16]
                       + Array("iPhone — agent".utf8))
    }

    func testLastRectLayout() {
        XCTAssertEqual(wire(RFBPseudoRect.lastRect()), [0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0x20])
    }

    func testMirroirStatusLayout() throws {
        let status = RFBMirroirStatus(agentDriving: true, hostFocusBorrowed: false, dragMode: .handback,
                                      paused: false, inputRefusal: nil)
        let bytes = wire(try RFBPseudoRect.mirroirStatus(status))
        let json = #"{"agentDriving":true,"dragMode":"handback","hostFocusBorrowed":false,"paused":false}"#
        XCTAssertEqual(bytes, [0, 0, 0, 0, 0, 0, 0, 0, 0x6D, 0x69, 0x72, 0x73, 0, 0, 0, UInt8(json.utf8.count)]
                       + Array(json.utf8))
        let decoded = try JSONDecoder().decode(RFBMirroirStatus.self, from: Data(bytes.dropFirst(16)))
        XCTAssertEqual(decoded, status)
    }

    func testOpenH264Layout() {
        let annexB: [UInt8] = [0, 0, 0, 1, 0x67, 0x42]
        let rect = RFBPseudoRect.openH264(rect: RFBRect(x: 0, y: 0, width: 390, height: 844),
                                          flags: [.resetContext], annexB: annexB)
        XCTAssertEqual(wire(rect), [0, 0, 0, 0, 0x01, 0x86, 0x03, 0x4C, 0, 0, 0, 50,
                                    0, 0, 0, 6, 0, 0, 0, 1] + annexB)
        let control = RFBPseudoRect.openH264(rect: .zero, flags: [.resetAllContexts], annexB: [])
        XCTAssertEqual(control.payload, [0, 0, 0, 0, 0, 0, 0, 2])
    }
}
