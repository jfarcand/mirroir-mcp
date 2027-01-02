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
// ABOUTME: Tests that the sequence header says frames are in display order, for headers of both VideoToolbox encoders.
// ABOUTME: The expected bytes were decoded by Chrome and WebKit, which then show each frame as it comes.

import XCTest
@testable import mirroir_mcp

final class H264FrameOrderTests: XCTestCase {

    private func bytes(_ hex: String) -> [UInt8] { hex.split(separator: " ").compactMap { UInt8($0, radix: 16) } }

    func testAHeaderWithoutUsabilityInformationGainsTheLimit() throws {
        let sps = bytes("27 42 c0 20 ab 40 52 05 8f 3c a8")
        let edited = try XCTUnwrap(H264FrameOrder.inDisplayOrder(sps))
        XCTAssertEqual(Array(edited.prefix(10)), Array(sps.prefix(10)), "size and profile stay")
        XCTAssertEqual(edited, bytes("27 42 c0 20 ab 40 52 05 8f 3c b0 0d a0 80 42 a0"))
        XCTAssertEqual(H264AnnexB.codecString(sps: edited), H264AnnexB.codecString(sps: sps))
        XCTAssertEqual(H264FrameOrder.inDisplayOrder(edited), edited, "once is enough")
    }

    func testTheSoftwareEncodersHeaderKeepsItsColours() throws {
        let sps = bytes("27 42 e0 20 a9 18 14 81 63 cf 2e 02 d4 08 08 08 c2 b5 ef 7c 04")
        let edited = try XCTUnwrap(H264FrameOrder.inDisplayOrder(sps))
        XCTAssertEqual(edited, bytes("27 42 e0 20 a9 18 14 81 63 cf 2e 02 d4 08 08 08 c2 b5 ef 7c 0d a0 80 42 e0"))
        XCTAssertEqual(H264FrameOrder.inDisplayOrder(edited), edited)
    }

    func testWhatCannotBeReadIsLeftAlone() {
        XCTAssertNil(H264FrameOrder.inDisplayOrder([]))
        XCTAssertNil(H264FrameOrder.inDisplayOrder(bytes("28 ce 3c 80 00")), "a picture parameter set")
        XCTAssertNil(H264FrameOrder.inDisplayOrder(bytes("27 42 c0 20 ab")), "cut short")
        XCTAssertNil(H264FrameOrder.inDisplayOrder(bytes("27 64 00 20 ac 2b 40 52 05 8f 3c a8")), "High has more fields")
        XCTAssertNil(H264FrameOrder.inDisplayOrder([0x27, 0x42, 0xC0, 0x20] + [UInt8](repeating: 0, count: 20)))
    }
}
