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
// ABOUTME: Tests for the H.264 bitstream conversions: AVCC to Annex-B, SPS/PPS first, NAL splitting, codec strings.
// ABOUTME: Uses synthetic AVCC samples, so every length-size and truncation case is pinned without an encoder.

import Foundation
import XCTest
@testable import mirroir_mcp

final class H264AnnexBTests: XCTestCase {

    private let sps: [UInt8] = [0x67, 0x42, 0xE0, 0x1F, 0xAB]
    private let pps: [UInt8] = [0x68, 0xCE, 0x3C, 0x80]
    private let idr: [UInt8] = [0x65, 0x88, 0x84, 0x00, 0x21]
    private let slice: [UInt8] = [0x41, 0x9A, 0x02]
    // Typed, so concatenations stay quick to type-check on older compilers.
    private let startCode: [UInt8] = [0, 0, 0, 1]
    private let shortStartCode: [UInt8] = [0, 0, 1]

    private func length(_ value: UInt8) -> [UInt8] { [0, 0, 0, value] }

    func testFourByteLengthsBecomeStartCodes() throws {
        let avcc: [UInt8] = length(5) + idr + length(3) + slice
        let annexB = try H264AnnexB.annexB(fromAVCC: avcc, lengthSize: 4)
        XCTAssertEqual(annexB, startCode + idr + startCode + slice)
    }

    func testTwoAndOneByteLengths() throws {
        XCTAssertEqual(try H264AnnexB.annexB(fromAVCC: [0, 3] as [UInt8] + slice, lengthSize: 2), startCode + slice)
        XCTAssertEqual(try H264AnnexB.annexB(fromAVCC: [3] as [UInt8] + slice, lengthSize: 1), startCode + slice)
    }

    func testParameterSetsComeFirst() throws {
        let annexB = try H264AnnexB.annexB(fromAVCC: length(5) + idr, lengthSize: 4, parameterSets: [sps, pps])
        XCTAssertEqual(annexB, startCode + sps + startCode + pps + startCode + idr)
        XCTAssertEqual(H264AnnexB.nalUnitTypes(in: annexB), [7, 8, 5])
    }

    func testTruncatedSampleIsRefused() {
        XCTAssertThrowsError(try H264AnnexB.annexB(fromAVCC: length(9) + idr, lengthSize: 4))
        XCTAssertThrowsError(try H264AnnexB.annexB(fromAVCC: [0, 0], lengthSize: 4))
        XCTAssertThrowsError(try H264AnnexB.annexB(fromAVCC: [0, 0, 0, 0], lengthSize: 4))
        XCTAssertThrowsError(try H264AnnexB.annexB(fromAVCC: [1, 0x41], lengthSize: 3))
    }

    func testNALUnitsSplitOnThreeAndFourByteStartCodes() {
        let stream: [UInt8] = startCode + sps + shortStartCode + pps + startCode + slice
        XCTAssertEqual(H264AnnexB.nalUnits(in: stream), [sps, pps, slice])
        XCTAssertEqual(H264AnnexB.nalUnits(in: []), [])
    }

    func testCodecStringFromSPS() {
        XCTAssertEqual(H264AnnexB.codecString(sps: sps), "avc1.42E01F")
        XCTAssertNil(H264AnnexB.codecString(sps: pps))
        XCTAssertNil(H264AnnexB.codecString(sps: [0x67, 0x42]))
    }
}
