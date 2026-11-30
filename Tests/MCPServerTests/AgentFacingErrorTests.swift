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
// ABOUTME: Every error only the user can clear must name the user's action and tell the agent to stop, not loop.
// ABOUTME: Table-driven over every session-block move, every permission refusal, and the connection refusals.

import CoreGraphics
import XCTest
import HelperLib
@testable import mirroir_mcp

final class AgentFacingErrorTests: XCTestCase {

    // MARK: - Session blocks

    func testEveryMoveOnlyTheUserCanMakeSaysToStop() {
        for move in SessionBlockMove.allCases {
            let refusal = SessionBlock(quoted: ["iPhone in Use", "[Try Again]"], move: move)
                .refusal(targetName: "iphone")
            XCTAssertTrue(refusal.contains(move.advice), "\(move): the advice names the action")
            XCTAssertEqual(refusal.contains(AgentInstruction.waitForUser), move.needsUser,
                           "\(move): \(refusal)")
        }
    }

    /// The agent can wait, or restart iPhone Mirroring on a plain "Connection Paused";
    /// every other block needs the user.
    func testOnlyWaitingAndARestartNeedNoUser() {
        let agentMoves = SessionBlockMove.allCases.filter { !$0.needsUser }
        XCTAssertEqual(Set(agentMoves), [.waitForCameraOrMicrophone, .waitWhileConnecting, .pressResume])
        for move in agentMoves where move != .pressResume {
            XCTAssertTrue(move.advice.contains("Wait"), "\(move): \(move.advice)")
        }
        XCTAssertTrue(SessionBlockMove.pressResume.advice.contains("restart_mirroring"))
    }

    // MARK: - Connection refusals

    private func refusal(for state: WindowState) -> String? {
        let bridge = StubBridge()
        bridge.state = state
        bridge.block = nil
        return InputSimulation(bridge: bridge).checkMirroringConnected(tag: "test")
    }

    func testAPausedOrUnreadableWindowSaysToStop() {
        for state in [WindowState.paused, .noWindow, .minimized] {
            let message = refusal(for: state) ?? ""
            XCTAssertTrue(message.contains(AgentInstruction.waitForUser), "\(state): \(message)")
            XCTAssertTrue(message.contains("No input was sent"), "\(state): \(message)")
        }
    }

    /// A minimized window is named as the cause: no input can reach it, and
    /// only the user can bring it back.
    func testAMinimizedWindowIsNamedAsTheCause() {
        let message = refusal(for: .minimized) ?? ""
        XCTAssertTrue(message.hasPrefix("Target 'iphone' has its window minimized"), message)
        XCTAssertTrue(message.contains("from the Dock"), message)
    }

    /// Asking "is the window visible?" sent a user with a visible window to
    /// reset Screen Recording again and again (mirroir-mcp#99).
    func testAScreenReadWithoutScreenRecordingNamesTheGrant() {
        let grantee = HostApp.Grantee.app(name: "iTerm")
        let message = ScreenReadFailure.message(
            "Failed to capture screenshot.", targetName: "iphone", state: .connected,
            capture: CaptureDiagnosis(screenRecordingGranted: false, miss: .targetNotInFront(.captureError),
                                      grantee: grantee))
        XCTAssertTrue(message.hasPrefix(
            "Failed to capture screenshot. Screen Recording is not granted, so the screen cannot be read. "
            + PermissionGuidance.hint(.screenRecording, grantee: grantee)), message)
        XCTAssertTrue(message.hasSuffix(AgentInstruction.waitForUser))
    }

    func testAScreenReadWithTheGrantInPlaceSaysWhatReturnedNothing() {
        let message = ScreenReadFailure.message(
            "Failed to capture screenshot.", targetName: "iphone", state: .connected,
            capture: CaptureDiagnosis(screenRecordingGranted: true, miss: .targetNotInFront(.captureError),
                                      grantee: nil))
        XCTAssertEqual(message, "Failed to capture screenshot. The capture returned no image: "
            + CaptureMiss.targetNotInFront(.captureError).explanation + ".")
    }

    func testAScreenReadOfAMinimizedWindowSaysSo() {
        let minimized = ScreenReadFailure.message(
            "Failed to capture screenshot.", targetName: "iphone", state: .minimized)
        XCTAssertTrue(minimized.hasPrefix(
            "Failed to capture screenshot. The 'iphone' window is minimized, so it shows nothing to read."),
            minimized)
        XCTAssertTrue(minimized.hasSuffix(AgentInstruction.waitForUser))
        for state in [WindowState.connected, .paused, .noWindow] {
            XCTAssertEqual(
                ScreenReadFailure.message("Failed to capture screenshot.", targetName: "iphone", state: state,
                                          capture: .unknown),
                "Failed to capture screenshot. Is the 'iphone' window visible?")
        }
        let gone = ScreenReadFailure.message("Failed to capture screenshot.", targetName: "iphone", state: .notRunning,
                                             capture: .unknown)
        XCTAssertTrue(gone.hasPrefix(
            "Failed to capture screenshot. 'iphone' is not running, so there is no screen to read. "
            + "The user must open iPhone Mirroring."), gone)
        XCTAssertTrue(gone.hasSuffix(AgentInstruction.waitForUser))
    }

    // MARK: - Permission refusals

    func testEveryPermissionRefusalLeavesTheChoiceToTheUser() {
        let refusals: [PermissionDecision] = [
            PermissionPolicy(skipPermissions: false, config: nil).checkTool("tap"),
            PermissionPolicy(skipPermissions: false, config: PermissionConfig(allow: ["swipe"]))
                .checkTool("tap"),
            PermissionPolicy(skipPermissions: false, config: PermissionConfig(allow: ["tap"], deny: ["tap"]))
                .checkTool("tap"),
            PermissionPolicy(skipPermissions: false, config: PermissionConfig(
                allow: ["tap"], perApp: ["Mail": AppToolRules(deny: ["tap"])]))
                .checkTool("tap", forApp: "Mail"),
            PermissionPolicy(skipPermissions: false, config: PermissionConfig(blockedApps: ["Wallet"]))
                .checkAppLaunch("Wallet"),
        ]
        for decision in refusals {
            guard case .denied(let reason) = decision else {
                return XCTFail("expected a refusal, got \(decision)")
            }
            XCTAssertTrue(reason.hasSuffix(AgentInstruction.userDecides), reason)
        }
    }
}
