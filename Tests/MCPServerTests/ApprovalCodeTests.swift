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
// ABOUTME: Tests for the approval code: its alphabet, an even draw, the two groups the Mac shows, and how a typed code is read.
// ABOUTME: The vectors are written here from RFC 8628 section 6.1 and from the code's own rules.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class ApprovalCodeTests: XCTestCase {

    private let length = TimingConstants.oauthApprovalCodeLength

    func testEveryLetterComesFromTheAlphabetOfRFC8628() {
        XCTAssertEqual(String(ApprovalCode.alphabet), "BCDFGHJKLMNPQRSTVWXZ")
        var byte: UInt8 = 0
        var drawn = Set<Character>()
        for _ in 0..<200 {
            let code = ApprovalCode.draw(length: length) {
                byte &+= 7
                return byte
            }
            XCTAssertEqual(code.count, length)
            drawn.formUnion(code)
        }
        XCTAssertEqual(drawn, Set(ApprovalCode.alphabet), "every letter can be drawn, and no other")
    }

    func testAByteOf240OrMoreIsDiscarded() {
        XCTAssertEqual(ApprovalCode.rejectionThreshold, 240)
        var bytes: [UInt8] = [240, 255, 0, 250, 19, 241, 20, 39, 239, 1].reversed()
        var asked = 0
        let code = ApprovalCode.draw(length: 6) {
            asked += 1
            return bytes.popLast() ?? 0
        }
        XCTAssertEqual(code, "BZBZZC", "0, 19, 20, 39, 239 and 1; the four bytes at or above 240 are skipped")
        XCTAssertEqual(asked, 10)
    }

    func testEveryLetterIsEquallyLikely() {
        var counts: [Character: Int] = [:]
        for byte in 0..<ApprovalCode.rejectionThreshold {
            let letter = ApprovalCode.draw(length: 1) { UInt8(byte) }
            counts[Character(letter), default: 0] += 1
        }
        XCTAssertEqual(Set(counts.values), [ApprovalCode.rejectionThreshold / ApprovalCode.alphabet.count])
    }

    func testACodeIsEightLettersShownInTwoGroupsAsARelaysUserCode() {
        XCTAssertEqual(length, 8)
        XCTAssertEqual(ApprovalCode.display("WDJBMJKL"), "WDJB-MJKL")
        XCTAssertTrue(RelayPairingResponse.isUserCode(ApprovalCode.display("WDJBMJKL")))
    }

    func testTypedInputIsReadWithoutHyphensSpacesOrCase() {
        for typed in ["WDJBMJKL", "WDJB-MJKL", "wdjb-mjkl", " wdjb mjkl ", "W-D-J-B-M-J-K-L", "wDjB - MjKl"] {
            XCTAssertEqual(ApprovalCode.normalized(typed, length: length), "WDJBMJKL", typed)
        }
        let refused = ["", "WDJBMJK", "WDJBMJKLL", "WDJBMJKA", "WDJBMJK1", "WDJB_MJKL", "WDJB\tMJKL",
                       "ＷＤＪＢＭＪＫＬ", "ßDJBMJKL", "no"]
        for typed in refused {
            XCTAssertNil(ApprovalCode.normalized(typed, length: length), typed)
        }
    }
}
