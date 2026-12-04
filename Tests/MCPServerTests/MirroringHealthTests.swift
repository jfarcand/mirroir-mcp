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
// ABOUTME: Tests that check_health and status phrase one reading of the window state, and agree on it.
// ABOUTME: Uses StubBridge for the window; the readings and the phrasing are the real ones.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class MirroringHealthTests: XCTestCase {

    private let window = WindowInfo(windowID: 1, position: CGPoint(x: 10, y: 20),
                                    size: CGSize(width: 410, height: 898), pid: 1)

    /// A hidden app on a connected mirror warns in check_health and is named in status.
    func testAHiddenAppIsReportedByBothTools() {
        let block = SessionBlock(quoted: ["iPhone in Use"], move: .pressResume)
        let reading = MirroringStateReading(state: .connected, info: window, block: block)
        let health = reading.healthLine(name: "iphone")
        XCTAssertFalse(health.ok)
        XCTAssertTrue(health.line.hasPrefix("[WARN] 'iphone' connected (window: 410x898), but its app is hidden."),
                      health.line)
        XCTAssertTrue(health.line.hasSuffix(block.move.advice), health.line)
        let status = reading.statusLine(name: "iphone")
        XCTAssertTrue(status.contains("Its app is hidden, so input will not reach it. \(block.move.advice)"), status)
    }

    /// The doctor reads the same state and warns on a hidden app as check_health does.
    func testTheDoctorPhrasesTheSameReading() {
        let block = SessionBlock(quoted: ["iPhone in Use"], move: .pressResume)
        let hidden = DoctorCommand.mirroringCheck(MirroringStateReading(state: .connected, info: window, block: block))
        XCTAssertEqual(hidden.status, .warned)
        XCTAssertEqual(hidden.fixHint, block.move.advice)
        let healthy = DoctorCommand.mirroringCheck(MirroringStateReading(state: .connected, info: window, block: nil))
        XCTAssertEqual(healthy.status, .passed)
        XCTAssertTrue(healthy.detail.hasPrefix("410x898"), healthy.detail)
        for state in [WindowState.paused, .noWindow, .minimized, .notRunning] {
            let check = DoctorCommand.mirroringCheck(MirroringStateReading(state: state, info: nil, block: nil))
            XCTAssertEqual(check.status, .failed, "\(state)")
            XCTAssertNotNil(check.fixHint, "\(state)")
        }
    }

    func testEveryStateHasAHealthVerdict() {
        let verdicts: [(WindowState, Bool)] = [(.connected, true), (.paused, false), (.noWindow, false),
                                               (.minimized, false), (.notRunning, false)]
        for (state, ok) in verdicts {
            let reading = MirroringStateReading(state: state, info: window, block: nil)
            XCTAssertEqual(reading.healthLine(name: "iphone").ok, ok, "\(state)")
            XCTAssertFalse(reading.statusLine(name: "iphone").isEmpty, "\(state)")
        }
    }

    /// The window is read only when connected, the session block only where a report names it.
    func testTheBridgeIsReadOnlyForWhatTheStateReports() {
        let bridge = StubBridge()
        bridge.state = .noWindow
        bridge.block = SessionBlock(quoted: ["Connection Paused"], move: .pressResume)
        let reading = MirroringStateReading.read(bridge)
        XCTAssertNil(reading.info)
        XCTAssertNil(reading.block)

        bridge.state = .paused
        let paused = MirroringStateReading.read(bridge)
        XCTAssertEqual(paused.block, bridge.block)
        XCTAssertEqual(paused.statusLine(name: "iphone"),
                       "Paused — the window says \(bridge.block?.said ?? ""). \(bridge.block?.move.advice ?? "")")
    }
}
