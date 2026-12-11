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
// ABOUTME: The AUTHENTICATED frame: its bytes, one per stream on serve's first admitted access token, never from the relay.
// ABOUTME: Driven through the codec by the in-test relay of RelayTestSupport; no socket is opened.

import XCTest
@testable import mirroir_mcp

final class RelayTunnelAuthenticatedTests: XCTestCase {

    // MARK: - Codec

    func testAuthenticatedIsAnEmptyStreamFrameOfVersionTwo() throws {
        let bytes = try RelayTunnelCodec.encode(.authenticated(streamID: 7))
        XCTAssertEqual(bytes, [0x02, 0x0d, 0x00, 0x00, 0x00, 0x00, 0x00, 0x07])
        XCTAssertEqual(try RelayTunnelCodec.decode(bytes), .authenticated(streamID: 7))
    }

    func testAuthenticatedNeedsAStreamAndNoPayload() {
        let onStreamZero: [UInt8] = [0x02, 0x0d, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        XCTAssertThrowsError(try RelayTunnelCodec.decode(onStreamZero)) {
            XCTAssertEqual($0 as? RelayDecodeFailure, RelayDecodeFailure(code: .protocolError, rule: 6))
        }
        let withPayload: [UInt8] = [0x02, 0x0d, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0xff]
        XCTAssertThrowsError(try RelayTunnelCodec.decode(withPayload)) {
            XCTAssertEqual($0 as? RelayDecodeFailure, RelayDecodeFailure(code: .protocolError, rule: 7))
        }
    }

    func testVersionOneIsGone() {
        XCTAssertEqual(RelayTunnelLimits.version, 0x02)
        XCTAssertEqual(RelayTunnelLimits.path, "/tunnel/v2")
        XCTAssertEqual(RelayTunnelLimits.subprotocol, "mirroir-tunnel.v2")
        let versionOneClose: [UInt8] = [0x01, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01]
        XCTAssertThrowsError(try RelayTunnelCodec.decode(versionOneClose)) {
            XCTAssertEqual($0 as? RelayDecodeFailure, RelayDecodeFailure(code: .unsupportedVersion, rule: 2))
        }
    }

    // MARK: - Session

    func testTheFirstAuthenticatedRequestOfAStreamIsToldOnce() {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        XCTAssertEqual(harness.local(1, .authenticated), [.send(.authenticated(streamID: 1))])
        XCTAssertEqual(harness.local(1, .authenticated), [], "a stream is told about once")
    }

    func testEachStreamIsToldOnItsOwn() {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        harness.openConnected(2)
        XCTAssertEqual(harness.local(2, .authenticated), [.send(.authenticated(streamID: 2))])
        XCTAssertEqual(harness.local(1, .authenticated), [.send(.authenticated(streamID: 1))])
    }

    func testAStreamWithNoAuthenticatedRequestSendsNone() {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        let actions = harness.local(1, .bytes([1, 2, 3])) + harness.local(1, .end)
        XCTAssertFalse(actions.contains { $0.frame?.type == .authenticated })
    }

    func testAClosedOrUnknownStreamSendsNone() {
        let harness = TunnelHarness.ready()
        XCTAssertEqual(harness.local(1, .authenticated), [], "never opened")
        harness.openConnected(1)
        harness.relaySends(.reset(streamID: 1, code: RelayErrorCode.cancelled.rawValue))
        XCTAssertEqual(harness.local(1, .authenticated), [], "closed by the relay")
    }

    func testAStreamThatSentItsCloseIsStillTold() {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        XCTAssertEqual(harness.local(1, .end), [.send(.close(streamID: 1))])
        XCTAssertEqual(harness.local(1, .authenticated), [.send(.authenticated(streamID: 1))])
    }

    func testAStreamHalfClosedByTheRelayIsStillTold() {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        harness.relaySends(.close(streamID: 1))
        XCTAssertEqual(harness.local(1, .authenticated), [.send(.authenticated(streamID: 1))])
    }

    func testAuthenticatedFromTheRelayIsATunnelError() {
        let harness = TunnelHarness.ready()
        harness.openConnected(1)
        XCTAssertEqual(harness.relaySends(.authenticated(streamID: 1)), [
            .send(goaway(.protocolError, last: 1)), .closeLocal(streamID: 1, graceful: true), .closeTransport,
            .ended(.localGoaway(.protocolError))])
    }
}
