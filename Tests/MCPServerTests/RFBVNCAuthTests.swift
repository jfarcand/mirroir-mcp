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
// ABOUTME: Tests VNC Authentication against known DES vectors computed outside this code (LibreSSL and OpenSSL des-ecb).
// ABOUTME: Also covers the per-byte bit reversal, zero padding, truncation and the constant-time comparison.

import XCTest
@testable import mirroir_mcp

final class RFBVNCAuthTests: XCTestCase {

    private func hex(_ text: String) -> [UInt8] {
        stride(from: 0, to: text.count, by: 2).compactMap { offset in
            let start = text.index(text.startIndex, offsetBy: offset)
            return UInt8(text[start..<text.index(start, offsetBy: 2)], radix: 16)
        }
    }

    /// The classic DES worked example (key 133457799BBCDFF1), whose
    /// ciphertext `openssl enc -des-ecb -nopad` reproduces: proves the
    /// CommonCrypto call is plain DES-ECB.
    func testDESKnownAnswer() throws {
        XCTAssertEqual(try RFBVNCAuth.desECBEncrypt(hex("0123456789abcdef"), key: hex("133457799bbcdff1")),
                       hex("85e813540f0ab405"))
    }

    /// Password "password", challenge 00..0f. The key and the response were
    /// computed with Python (bit reversal) and with both LibreSSL 3.3.6 and
    /// OpenSSL 4.1 `enc -des-ecb -K 0e86ceceeef64e26 -nopad`.
    func testVNCResponseKnownAnswer() throws {
        XCTAssertEqual(RFBVNCAuth.key(forPassword: "password"), hex("0e86ceceeef64e26"))
        XCTAssertEqual(try RFBVNCAuth.response(challenge: Array(0..<16), password: "password"),
                       hex("b866924125c8eebb9debc1db61c538e2"))
    }

    func testBitReversal() {
        XCTAssertEqual(RFBVNCAuth.reverseBits(0b0000_0001), 0b1000_0000)
        XCTAssertEqual(RFBVNCAuth.reverseBits(0b1100_1010), 0b0101_0011)
        XCTAssertEqual(RFBVNCAuth.reverseBits(0x70), 0x0E)  // "p"
        for byte in UInt8.min...UInt8.max {
            XCTAssertEqual(RFBVNCAuth.reverseBits(RFBVNCAuth.reverseBits(byte)), byte)
        }
    }

    func testKeyIsZeroPaddedAndTruncated() {
        XCTAssertEqual(RFBVNCAuth.key(forPassword: "ab"), [0x86, 0x46, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(RFBVNCAuth.key(forPassword: ""), [UInt8](repeating: 0, count: 8))
        XCTAssertEqual(RFBVNCAuth.key(forPassword: "12345678xyz"), RFBVNCAuth.key(forPassword: "12345678"))
    }

    func testEachHalfIsEncryptedIndependently() throws {
        let half: [UInt8] = [9, 8, 7, 6, 5, 4, 3, 2]
        let response = try RFBVNCAuth.response(challenge: half + half, password: "pw")
        XCTAssertEqual(Array(response[0..<8]), Array(response[8..<16]))
    }

    func testClientResponseRoundTripsThroughVerify() throws {
        let challenge = try RFBVNCAuth.makeChallenge()
        let response = try RFBVNCAuth.response(challenge: challenge, password: "Tr0ub4dr")
        XCTAssertTrue(try RFBVNCAuth.verify(response: response, challenge: challenge, password: "Tr0ub4dr"))
        XCTAssertFalse(try RFBVNCAuth.verify(response: response, challenge: challenge, password: "Tr0ub4dR"))
        XCTAssertFalse(try RFBVNCAuth.verify(response: Array(response.prefix(15)), challenge: challenge,
                                             password: "Tr0ub4dr"))
    }

    func testWrongChallengeLengthThrows() {
        XCTAssertThrowsError(try RFBVNCAuth.response(challenge: [1, 2, 3], password: "x")) { error in
            XCTAssertEqual(error as? RFBVNCAuthError, .wrongLength(3))
        }
    }

    func testConstantTimeEqual() {
        XCTAssertTrue(RFBVNCAuth.constantTimeEqual([1, 2, 3], [1, 2, 3]))
        XCTAssertFalse(RFBVNCAuth.constantTimeEqual([1, 2, 3], [1, 2, 4]))
        XCTAssertFalse(RFBVNCAuth.constantTimeEqual([1, 2, 3], [1, 2]))
    }
}
