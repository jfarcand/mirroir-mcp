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
// ABOUTME: Tests WindowInputPolicy: window records only on measured macOS versions, and the windowInput setting forcing either path.
// ABOUTME: Also checks the doctor line that reports the chosen path.

import XCTest
@testable import mirroir_mcp

final class WindowInputPolicyTests: XCTestCase {

    private typealias Version = WindowInputPolicy.MacOSVersion
    private let measured = WindowInputPolicy.lastMeasured
    private let later = WindowInputPolicy.MacOSVersion(major: 27, minor: 3)

    func testAutoUsesWindowRecordsOnMeasuredMacOS() {
        for version in [Version(major: 15, minor: 7), Version(major: 26, minor: 5),
                        Version(major: 27, minor: 0), Version(major: 27, minor: 2)] {
            let decision = WindowInputPolicy.decide(setting: "auto", macOS: version)
            XCTAssertTrue(decision.usesWindow, "macOS \(version)")
            XCTAssertEqual(decision.reason, "measured through macOS 27.2, this Mac runs \(version)")
        }
    }

    /// jfarcand/mirroir-mcp#84: macOS 27.3 accepted the records and dropped
    /// them while 27.2.1 delivers them, so the ceiling is a minor version.
    func testAutoUsesHIDPastTheMeasuredMinorVersion() {
        for version in [later, Version(major: 28, minor: 0)] {
            let decision = WindowInputPolicy.decide(setting: "auto", macOS: version)
            XCTAssertFalse(decision.usesWindow, "macOS \(version)")
            XCTAssertTrue(decision.reason.contains("not measured on macOS \(version)"), decision.reason)
            XCTAssertTrue(decision.reason.contains("set windowInput to on"), decision.reason)
        }
    }

    func testVersionsCompareByMajorThenMinor() {
        XCTAssertLessThan(Version(major: 26, minor: 9), Version(major: 27, minor: 0))
        XCTAssertLessThan(Version(major: 27, minor: 2), Version(major: 27, minor: 3))
        XCTAssertEqual(Version(OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 1)),
                       Version(major: 27, minor: 2))
    }

    func testTheSettingForcesEitherPath() {
        XCTAssertTrue(WindowInputPolicy.decide(setting: "on", macOS: later).usesWindow)
        XCTAssertTrue(WindowInputPolicy.decide(setting: "ON", macOS: later).usesWindow)
        XCTAssertFalse(WindowInputPolicy.decide(setting: "off", macOS: measured).usesWindow)
    }

    func testAnUnknownSettingBehavesLikeAutoAndSaysSo() {
        let decision = WindowInputPolicy.decide(setting: "hid", macOS: measured)
        XCTAssertTrue(decision.usesWindow)
        XCTAssertTrue(decision.reason.hasPrefix("windowInput \"hid\" is not auto, on or off"),
                      decision.reason)
        XCTAssertFalse(WindowInputPolicy.decide(setting: "", macOS: later).usesWindow)
    }

    func testDoctorReportsThePath() {
        let hid = DoctorCommand.checkInputPath(
            WindowInputPolicy.decide(setting: "off", macOS: measured))
        XCTAssertEqual(hid.status, .passed)
        XCTAssertEqual(hid.detail,
                       "HID input (iPhone Mirroring comes to the front for each action): windowInput is off")
        let window = DoctorCommand.checkInputPath(
            WindowInputPolicy.decide(setting: "auto", macOS: measured))
        XCTAssertTrue(window.detail.hasPrefix("window records"), window.detail)
    }
}
