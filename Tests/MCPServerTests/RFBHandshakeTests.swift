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
// ABOUTME: Handshake transcripts for RFB 3.3, 3.7 and 3.8 clients on the VNC-password and token paths.
// ABOUTME: Covers refusing None and unoffered types, wrong passwords, 3.3 on the token path, chunked input and pipelined bytes.

import XCTest
@testable import mirroir_mcp

final class RFBHandshakeTests: XCTestCase {

    private let challenge: [UInt8] = Array(0..<16)
    private let password = "s3cret!x"
    private let serverInit = RFBServerInit(width: 4, height: 3, pixelFormat: .bgra32, name: "XR")

    private func handshake(_ auth: RFBAuthMode) throws -> RFBHandshake {
        try RFBHandshake(auth: auth, serverInit: serverInit, challenge: challenge)
    }

    private func versionBytes(_ minor: Int) -> [UInt8] {
        Array(String(format: "RFB 003.%03d\n", minor).utf8)
    }

    private func goodResponse() throws -> [UInt8] {
        try RFBVNCAuth.response(challenge: challenge, password: password)
    }

    private func assertFailed(_ output: RFBHandshakeOutput, _ machine: RFBHandshake,
                              file: StaticString = #filePath, line: UInt = #line) {
        guard case .failed = output.outcome else {
            return XCTFail("expected failure, got \(String(describing: output.outcome))", file: file, line: line)
        }
        guard case .failed = machine.state else {
            return XCTFail("state is \(machine.state)", file: file, line: line)
        }
    }

    // MARK: - VNC password path

    func testRFB38VNCAuthTranscript() throws {
        var machine = try handshake(.vncPassword(password))
        XCTAssertEqual(machine.receive(versionBytes(8)).reply, [1, 2])
        XCTAssertEqual(machine.receive([2]).reply, challenge)
        XCTAssertEqual(machine.receive(try goodResponse()).reply, [0, 0, 0, 0])
        let output = machine.receive([1])
        XCTAssertEqual(output.reply, serverInit.serialized())
        XCTAssertEqual(output.outcome, .established(RFBSessionStart(
            version: .v3_8, securityType: .vncAuthentication, shared: true, leftover: [])))
        XCTAssertEqual(machine.state, .established)
        XCTAssertEqual(machine.receive([9, 9]), RFBHandshakeOutput())
    }

    func testRFB37VNCAuthTranscript() throws {
        var machine = try handshake(.vncPassword(password))
        XCTAssertEqual(machine.receive(versionBytes(7)).reply, [1, 2])
        XCTAssertEqual(machine.receive([2]).reply, challenge)
        XCTAssertEqual(machine.receive(try goodResponse()).reply, [0, 0, 0, 0])
        XCTAssertEqual(machine.receive([0]).outcome, .established(RFBSessionStart(
            version: .v3_7, securityType: .vncAuthentication, shared: false, leftover: [])))
    }

    func testRFB33ServerChoosesVNCAuthAsU32() throws {
        var machine = try handshake(.vncPassword(password))
        XCTAssertEqual(machine.receive(versionBytes(3)).reply, [0, 0, 0, 2] + challenge)
        XCTAssertEqual(machine.receive(try goodResponse()).reply, [0, 0, 0, 0])
        XCTAssertEqual(machine.receive([1]).outcome, .established(RFBSessionStart(
            version: .v3_3, securityType: .vncAuthentication, shared: true, leftover: [])))
    }

    func testWrongPasswordFailsWithReasonOn38() throws {
        var machine = try handshake(.vncPassword(password))
        _ = machine.receive(versionBytes(8))
        _ = machine.receive([2])
        let output = machine.receive(try RFBVNCAuth.response(challenge: challenge, password: "guess"))
        XCTAssertEqual(output.reply, [0, 0, 0, 1, 0, 0, 0, 21] + Array("authentication failed".utf8))
        assertFailed(output, machine)
        XCTAssertEqual(machine.receive([1]), RFBHandshakeOutput())
    }

    func testWrongPasswordFailsWithoutReasonOn37And33() throws {
        for minor in [7, 3] {
            var machine = try handshake(.vncPassword(password))
            _ = machine.receive(versionBytes(minor))
            if minor == 7 { _ = machine.receive([2]) }
            let output = machine.receive([UInt8](repeating: 0, count: 16))
            XCTAssertEqual(output.reply, [0, 0, 0, 1], "3.\(minor)")
            assertFailed(output, machine)
        }
    }

    func testPasswordOnlyFirstEightBytesCount() throws {
        var machine = try handshake(.vncPassword("12345678-ignored"))
        _ = machine.receive(versionBytes(8))
        _ = machine.receive([2])
        let response = try RFBVNCAuth.response(challenge: challenge, password: "12345678")
        XCTAssertEqual(machine.receive(response).reply, [0, 0, 0, 0])
    }

    // MARK: - Refusing None and unoffered types

    func testSelectingNoneIsRefusedOnBothPaths() throws {
        for auth in [RFBAuthMode.vncPassword(password), .preAuthenticatedToken] {
            var machine = try handshake(auth)
            _ = machine.receive(versionBytes(8))
            let output = machine.receive([1])
            XCTAssertEqual(Array(output.reply.prefix(4)), [0, 0, 0, 1])
            XCTAssertTrue(String(decoding: output.reply.dropFirst(8), as: UTF8.self).contains("not offered"))
            assertFailed(output, machine)
        }
    }

    func testNoneIsNeverOffered() throws {
        for auth in [RFBAuthMode.vncPassword(password), .preAuthenticatedToken] {
            for minor in [7, 8] {
                var machine = try handshake(auth)
                let list = machine.receive(versionBytes(minor)).reply
                XCTAssertEqual(list.first, 1)
                XCTAssertFalse(list.dropFirst().contains(1))
            }
        }
    }

    func testVNCPathRefusesTheTokenType() throws {
        var machine = try handshake(.vncPassword(password))
        _ = machine.receive(versionBytes(7))
        let output = machine.receive([RFBSecurityType.mirroirToken.rawValue])
        XCTAssertEqual(output.reply, [0, 0, 0, 1])
        assertFailed(output, machine)
    }

    func testTokenPathRefusesVNCAuth() throws {
        var machine = try handshake(.preAuthenticatedToken)
        _ = machine.receive(versionBytes(8))
        assertFailed(machine.receive([2]), machine)
    }

    // MARK: - Token path

    func testTokenPathTranscript() throws {
        var machine = try handshake(.preAuthenticatedToken)
        XCTAssertEqual(machine.receive(versionBytes(8)).reply, [1, 77])
        XCTAssertEqual(machine.receive([77]).reply, [0, 0, 0, 0])
        XCTAssertEqual(machine.receive([1]).outcome, .established(RFBSessionStart(
            version: .v3_8, securityType: .mirroirToken, shared: true, leftover: [])))
    }

    func testTokenPathRefusesRFB33() throws {
        var machine = try handshake(.preAuthenticatedToken)
        let output = machine.receive(versionBytes(3))
        let reason = Array("this endpoint requires RFB 3.7 or later".utf8)
        let refusal: [UInt8] = [0, 0, 0, 0, 0, 0, 0, UInt8(reason.count)]
        XCTAssertEqual(output.reply, refusal + reason)
        assertFailed(output, machine)
    }

    // MARK: - Framing

    func testMalformedVersionClosesWithoutReply() throws {
        var machine = try handshake(.vncPassword(password))
        let output = machine.receive(Array("HTTP/1.1 200".utf8))
        XCTAssertEqual(output.reply, [])
        assertFailed(output, machine)
    }

    func testByteAtATimeInputGivesTheSameTranscript() throws {
        var machine = try handshake(.vncPassword(password))
        let clientBytes = versionBytes(8) + [2] + (try goodResponse()) + [1]
        var reply: [UInt8] = []
        var outcome: RFBHandshakeOutcome?
        for byte in clientBytes {
            let output = machine.receive([byte])
            reply += output.reply
            if let finished = output.outcome { outcome = finished }
        }
        let offer: [UInt8] = [1, 2]
        let securityOK: [UInt8] = [0, 0, 0, 0]
        XCTAssertEqual(reply, offer + challenge + securityOK + serverInit.serialized())
        XCTAssertEqual(outcome, .established(RFBSessionStart(
            version: .v3_8, securityType: .vncAuthentication, shared: true, leftover: [])))
    }

    func testBytesPipelinedAfterClientInitAreHandedOver() throws {
        var machine = try handshake(.preAuthenticatedToken)
        let pipelined = RFBClientMessage.setEncodings([RFBEncoding.raw]).serialized()
        let output = machine.receive(versionBytes(8) + [77, 1] + pipelined)
        XCTAssertEqual(output.reply, [1, 77, 0, 0, 0, 0] + serverInit.serialized())
        XCTAssertEqual(output.outcome, .established(RFBSessionStart(
            version: .v3_8, securityType: .mirroirToken, shared: true, leftover: pipelined)))
    }

    func testServerInitCanChangeBeforeClientInit() throws {
        var machine = try handshake(.preAuthenticatedToken)
        _ = machine.receive(versionBytes(8) + [77])
        machine.serverInit.width = 390
        machine.serverInit.height = 844
        let reply = machine.receive([1]).reply
        XCTAssertEqual(Array(reply.prefix(4)), [0x01, 0x86, 0x03, 0x4C])
    }

    func testEmptyPasswordIsRefused() {
        XCTAssertThrowsError(try handshake(.vncPassword(""))) { error in
            XCTAssertEqual(error as? RFBVNCAuthError, .emptyPassword)
        }
    }

    func testChallengeMustBeSixteenBytes() {
        XCTAssertThrowsError(try RFBHandshake(auth: .preAuthenticatedToken, serverInit: serverInit,
                                              challenge: [1, 2, 3]))
    }

    func testRandomChallengesDiffer() throws {
        XCTAssertNotEqual(try RFBVNCAuth.makeChallenge(), try RFBVNCAuth.makeChallenge())
    }
}
