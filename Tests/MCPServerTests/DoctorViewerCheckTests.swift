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
// ABOUTME: Tests for doctor's viewer line: off, on with a usable password, and on with a password serve would refuse.
// ABOUTME: Also reads an installed agent's plist to tell whether it runs serve with --viewer.

import XCTest
@testable import mirroir_mcp

final class DoctorViewerCheckTests: XCTestCase {

    private var directory: String!

    override func setUpWithError() throws {
        directory = NSTemporaryDirectory() + "doctor-viewer-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        chmod(directory, 0o700)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(atPath: directory)
    }

    private func verdict(enabled: Bool, file: String) -> DoctorCheck {
        DoctorViewerCheck.verdict(enabled: enabled, passwordFile: file, viewerPort: 8766, vncPort: 5901,
                                  dragMode: "handback")
    }

    func testOffPasses() {
        let check = verdict(enabled: false, file: directory + "/absent")
        XCTAssertEqual(check.status, .passed)
        XCTAssertTrue(check.detail.hasPrefix("off"))
    }

    func testOnWithAPrivatePasswordPasses() throws {
        let file = directory + "/viewer-password"
        XCTAssertTrue(try ViewerPassword.create(path: file))
        let check = verdict(enabled: true, file: file)
        XCTAssertEqual(check.status, .passed)
        XCTAssertTrue(check.detail.contains("VNC 127.0.0.1:5901"), check.detail)
    }

    func testOnWithoutAPasswordFailsWithTheFix() {
        let check = verdict(enabled: true, file: directory + "/absent")
        XCTAssertEqual(check.status, .failed)
        XCTAssertTrue(check.fixHint?.contains("install-agent --viewer") ?? false)
    }

    func testTheInstalledAgentsArgumentsSayWhetherItRunsTheViewer() throws {
        let plist = directory + "/agent.plist"
        let job = InstallAgentCommand.plist(executable: "/x/mirroir-mcp", port: 8765, logPath: "/x/log", viewer: true)
        try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: plist))
        XCTAssertTrue(DoctorViewerCheck.agentRunsViewer(plistPath: plist))
        XCTAssertFalse(DoctorViewerCheck.agentRunsViewer(plistPath: directory + "/none.plist"))
        XCTAssertTrue(DoctorViewerCheck.isOn(setting: false, plistPath: plist))
        XCTAssertTrue(DoctorViewerCheck.isOn(setting: true, plistPath: directory + "/none.plist"))
        XCTAssertFalse(DoctorViewerCheck.isOn(setting: false, plistPath: directory + "/none.plist"))
    }
}
