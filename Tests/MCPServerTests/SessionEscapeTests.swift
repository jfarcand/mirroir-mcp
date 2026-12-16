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
// ABOUTME: Tests for the session-escape plugin framework (camera dialog / resume overlay).
// ABOUTME: Uses a recording click closure so no real CGEvent clicks are posted.

import XCTest
import CoreGraphics
import HelperLib
@testable import mirroir_mcp

final class SessionEscapeTests: XCTestCase {

    // MARK: - ContinuityDialogEscape

    func testContinuityDialogEscapeClicksDismissButton() {
        let bridge = StubBridge()
        bridge.pausedButtonPoint = CGPoint(x: 1474, y: 570)
        var clicks: [CGPoint] = []

        let acted = ContinuityDialogEscape().attemptEscape(
            bridge: bridge, click: { clicks.append($0) }, tag: "test")

        XCTAssertTrue(acted)
        XCTAssertEqual(clicks.count, 1)
        XCTAssertEqual(clicks.first?.x, 1474)
        XCTAssertEqual(clicks.first?.y, 570)
    }

    func testContinuityDialogEscapeNoOpWhenNoButton() {
        let bridge = StubBridge()
        bridge.pausedButtonPoint = nil
        var clicks: [CGPoint] = []

        let acted = ContinuityDialogEscape().attemptEscape(
            bridge: bridge, click: { clicks.append($0) }, tag: "test")

        XCTAssertFalse(acted)
        XCTAssertTrue(clicks.isEmpty)
    }

    /// "Connection Paused" shares the dialog buttons' "Resume" title. Clicking it
    /// would take the host's focus, so the clicking escape leaves it alone.
    func testContinuityDialogEscapeDeclinesConnectionPaused() {
        let bridge = StubBridge()
        bridge.state = .paused
        bridge.pausedButtonPoint = CGPoint(x: 1548, y: 707)
        bridge.block = SessionBlock(quoted: ["Connection Paused", "[Resume]"], move: .pressResume)
        var clicks: [CGPoint] = []

        let acted = ContinuityDialogEscape().attemptEscape(
            bridge: bridge, click: { clicks.append($0) }, tag: "test")

        XCTAssertFalse(acted)
        XCTAssertTrue(clicks.isEmpty)
    }

    func testRegistryPressesResumeWithoutAClickOnConnectionPaused() {
        let bridge = StubBridge()
        bridge.state = .paused
        bridge.pausedButtonPoint = CGPoint(x: 1548, y: 707)
        bridge.block = SessionBlock(quoted: ["Connection Paused", "[Resume]"], move: .pressResume)
        bridge.connectOnResume = true
        var clicks: [CGPoint] = []

        let acted = SessionEscapeRegistry.attemptEscape(
            bridge: bridge, click: { clicks.append($0) }, tag: "test")

        XCTAssertTrue(acted)
        XCTAssertTrue(clicks.isEmpty, "no click: the host keeps its focus and cursor")
        XCTAssertEqual(bridge.pressResumeCount, 1)
        XCTAssertEqual(bridge.state, .connected)
    }

    /// "Unlock Your iPhone" shows on a locked iPhone: its Connect reconnects it
    /// (iPhone 16, 2026-12-07), so it is clicked like any dialog button.
    func testRegistryPressesConnectOnUnlockYourIPhone() {
        let bridge = StubBridge()
        bridge.state = .paused
        bridge.pausedButtonPoint = CGPoint(x: 1517, y: 693)
        bridge.block = SessionBlock(quoted: ["Unlock Your iPhone", "[Connect]"], move: .unlockIPhone)
        var clicks: [CGPoint] = []

        let acted = SessionEscapeRegistry.attemptEscape(
            bridge: bridge, click: { clicks.append($0) }, tag: "test")

        XCTAssertTrue(acted)
        XCTAssertEqual(clicks, [CGPoint(x: 1517, y: 693)])
    }

    /// "iPhone in Use" stays on the Mac until Connect is pressed: its Connect
    /// reconnected the iPhone, unlocked or not (2026-12-16), so it is clicked
    /// like any dialog button.
    func testRegistryPressesConnectOnIPhoneInUse() {
        let bridge = StubBridge()
        bridge.state = .paused
        bridge.pausedButtonPoint = CGPoint(x: 1520, y: 701)
        bridge.block = SessionBlock(quoted: ["iPhone in Use", "[Connect]"], move: .lockIPhone)
        var clicks: [CGPoint] = []

        let acted = SessionEscapeRegistry.attemptEscape(
            bridge: bridge, click: { clicks.append($0) }, tag: "test")

        XCTAssertTrue(acted)
        XCTAssertEqual(clicks, [CGPoint(x: 1520, y: 701)])
    }

    /// A Mac prompt's OK would answer it for the user: nothing is pressed on it.
    func testRegistryLeavesMacPromptsAlone() {
        for move in [SessionBlockMove.approveOnMac, .unlockMac] {
            let bridge = StubBridge()
            bridge.state = .paused
            bridge.pausedButtonPoint = CGPoint(x: 1520, y: 701)
            bridge.block = SessionBlock(quoted: ["Touch ID", "[OK]"], move: move)
            bridge.connectOnResume = true
            var clicks: [CGPoint] = []

            let acted = SessionEscapeRegistry.attemptEscape(
                bridge: bridge, click: { clicks.append($0) }, tag: "test")

            XCTAssertFalse(acted, "\(move)")
            XCTAssertTrue(clicks.isEmpty, "\(move): no click")
            XCTAssertEqual(bridge.pressResumeCount, 0, "\(move): no AX press either")
            XCTAssertEqual(bridge.state, .paused)
        }
    }

    /// A dialog no phrase names reads as `clearOnMac`; its OK is still clicked,
    /// because that click is what frees the camera trap.
    func testRegistryStillClicksAnUnnamedDialog() {
        let bridge = StubBridge()
        bridge.state = .paused
        bridge.pausedButtonPoint = CGPoint(x: 205, y: 515)
        bridge.block = SessionBlock(quoted: ["iPhone camera is not available from Mac", "[OK]"],
                                    move: .clearOnMac)
        var clicks: [CGPoint] = []

        let acted = SessionEscapeRegistry.attemptEscape(
            bridge: bridge, click: { clicks.append($0) }, tag: "test")

        XCTAssertTrue(acted)
        XCTAssertEqual(clicks, [CGPoint(x: 205, y: 515)])
    }

    // MARK: - ResumeOverlayEscape

    func testResumeOverlayEscapePressesResume() {
        let bridge = StubBridge()
        bridge.pressResumeResult = true
        XCTAssertTrue(
            ResumeOverlayEscape().attemptEscape(bridge: bridge, click: { _ in }, tag: "test"))
    }

    // MARK: - Registry dispatch order

    func testRegistryPrefersContinuityDialogOverResume() {
        // Camera dialog present (titled button) → it handles the escape; the
        // resume overlay plugin must not run (state stays paused, no resume flip).
        let bridge = StubBridge()
        bridge.state = .paused
        bridge.pausedButtonPoint = CGPoint(x: 205, y: 515)
        bridge.connectOnResume = true
        var clicks: [CGPoint] = []

        let acted = SessionEscapeRegistry.attemptEscape(
            bridge: bridge, click: { clicks.append($0) }, tag: "test")

        XCTAssertTrue(acted)
        XCTAssertEqual(clicks.count, 1, "camera-dialog escape should act first")
        XCTAssertEqual(bridge.state, .paused,
            "resume overlay must not run when the camera dialog handled the escape")
    }

    func testRegistryFallsBackToResumeWhenNoDialog() {
        // No titled button → resume overlay plugin AX-presses (no click fired).
        let bridge = StubBridge()
        bridge.pausedButtonPoint = nil
        bridge.pressResumeResult = true
        var clicks: [CGPoint] = []

        let acted = SessionEscapeRegistry.attemptEscape(
            bridge: bridge, click: { clicks.append($0) }, tag: "test")

        XCTAssertTrue(acted)
        XCTAssertTrue(clicks.isEmpty, "no dialog button → resume via AX-press, no click")
    }

    func testRegistryReturnsFalseWhenNoPluginApplies() {
        // No button and resume fails → nothing acted.
        let bridge = StubBridge()
        bridge.pausedButtonPoint = nil
        bridge.pressResumeResult = false
        XCTAssertFalse(
            SessionEscapeRegistry.attemptEscape(bridge: bridge, click: { _ in }, tag: "test"))
    }
}
