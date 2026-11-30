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
// ABOUTME: Tests for the display crop behind the second ScreenCaptureKit path and check_health's capture line.
// ABOUTME: Covers mirroir-mcp#99: a window capture that returns nothing with Screen Recording granted.

import CoreGraphics
import XCTest
@testable import mirroir_mcp

final class WindowDisplayCropTests: XCTestCase {

    private let laptop = CGRect(x: 0, y: 0, width: 1710, height: 1107)
    private let leftMonitor = CGRect(x: -2560, y: -300, width: 2560, height: 1440)

    func testAWindowOnTheMainDisplayKeepsItsFrame() {
        let window = CGRect(x: 1001, y: 31, width: 387, height: 849)

        let crop = WindowDisplayCrop.locate(windowFrame: window, displayFrames: [laptop, leftMonitor])

        XCTAssertEqual(crop, WindowDisplayCrop(displayIndex: 0, sourceRect: window))
    }

    func testAWindowOnAnotherDisplayIsPlacedFromThatDisplaysOrigin() {
        let window = CGRect(x: -2000, y: -100, width: 350, height: 771)

        let crop = WindowDisplayCrop.locate(windowFrame: window, displayFrames: [laptop, leftMonitor])

        XCTAssertEqual(crop, WindowDisplayCrop(
            displayIndex: 1, sourceRect: CGRect(x: 560, y: 200, width: 350, height: 771)))
    }

    /// A clipped crop would no longer map one to one onto the window, and taps
    /// are placed from that mapping.
    func testAWindowAcrossTwoDisplaysGetsNoCrop() {
        let window = CGRect(x: -100, y: 100, width: 350, height: 771)

        XCTAssertNil(WindowDisplayCrop.locate(windowFrame: window, displayFrames: [laptop, leftMonitor]))
    }

    /// iPhone Mirroring parks its window far off screen at times (seen at x=18692).
    func testAWindowOffEveryDisplayGetsNoCrop() {
        let window = CGRect(x: 18692, y: 35, width: 420, height: 921)

        XCTAssertNil(WindowDisplayCrop.locate(windowFrame: window, displayFrames: [laptop]))
    }

    func testAnEmptyFrameGetsNoCrop() {
        XCTAssertNil(WindowDisplayCrop.locate(windowFrame: .zero, displayFrames: [laptop]))
    }
}

final class CaptureHealthLineTests: XCTestCase {

    private let grantee = HostApp.Grantee.app(name: "iTerm")

    func testACaptureReportsItsLatency() {
        XCTAssertEqual(
            CaptureHealthLine.line(captureMs: 200, captured: true, miss: nil,
                                   screenRecordingGranted: true, grantee: grantee),
            "[ok] Screen capture working (200 ms)")
    }

    /// The report in mirroir-mcp#99: the grant is on, and the line blamed it anyway.
    func testWithTheGrantInPlaceTheLineNamesWhatFailedNotThePermission() {
        let line = CaptureHealthLine.line(
            captureMs: 900, captured: false, miss: .targetNotInFront(.captureError),
            screenRecordingGranted: true, grantee: grantee)

        XCTAssertTrue(line.hasPrefix(
            "[FAIL] Screen capture returned no image although Screen Recording is granted: "), line)
        XCTAssertTrue(line.contains("ScreenCaptureKit returned no image (error)"), line)
        XCTAssertTrue(line.contains("Bring iPhone Mirroring to the front"), line)
        XCTAssertFalse(line.contains(PermissionGuidance.hint(.screenRecording, grantee: grantee)), line)
    }

    func testAFailedFallbackWithTheGrantInPlaceSuggestsTheRestart() {
        let line = CaptureHealthLine.line(
            captureMs: 900, captured: false, miss: .screencaptureFailed(.windowNotShareable),
            screenRecordingGranted: true, grantee: grantee)

        XCTAssertTrue(line.contains("(not_shareable)"), line)
        XCTAssertTrue(line.hasSuffix(PermissionGuidance.restart(grantee) + "."), line)
    }

    func testWithoutTheGrantTheLineStillPointsAtThePermission() {
        let expected = "[FAIL] Screen capture failed — "
            + PermissionGuidance.hint(.screenRecording, grantee: grantee)

        for granted in [false, nil] as [Bool?] {
            XCTAssertEqual(
                CaptureHealthLine.line(captureMs: 0, captured: false, miss: .targetNotInFront(.captureError),
                                       screenRecordingGranted: granted, grantee: grantee),
                expected)
        }
        XCTAssertEqual(
            CaptureHealthLine.line(captureMs: 0, captured: false, miss: nil,
                                   screenRecordingGranted: true, grantee: grantee),
            expected, "with no recorded reason there is nothing better to say")
    }
}
