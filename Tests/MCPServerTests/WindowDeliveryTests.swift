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
// ABOUTME: Tests which input InputSimulation posts straight to the target's window and which keeps the HID path.
// ABOUTME: Pins taps and keys to the window poster with no activation, and swipes and drags off it.

import CoreGraphics
import HelperLib
import XCTest
@testable import mirroir_mcp

final class WindowDeliveryTests: XCTestCase {

    private let windowID: CGWindowID = 4242
    private let windowPID: pid_t = 777

    /// A connected target that is NOT front and is not a running process:
    /// any input that needed activation would be refused, and nothing on the
    /// Mac running the tests is brought forward.
    private func makeInput(
        poster: RecordingWindowPoster?, keys: RecordingKeyPoster = RecordingKeyPoster(),
        windowID: CGWindowID? = nil
    ) -> InputSimulation {
        let bridge = StubBridge()
        bridge.processRunning = false
        bridge.frontmost = false
        bridge.windowInfo = WindowInfo(
            windowID: windowID ?? self.windowID, position: CGPoint(x: 100, y: 50),
            size: CGSize(width: 410, height: 898), pid: windowPID)
        return InputSimulation(bridge: bridge, keyboardLayouts: .usQWERTY,
                               keyPoster: keys, windowPoster: poster)
    }

    // MARK: - Pointing

    func testATapIsPostedToTheWindowWithoutActivatingTheTarget() {
        let poster = RecordingWindowPoster()
        XCTAssertNil(makeInput(poster: poster).tap(x: 200, y: 300, cursorMode: nil))
        let point = CGPoint(x: 200, y: 300)
        XCTAssertEqual(poster.buttons, [
            .init(down: true, point: point, clickCount: 1, windowID: windowID),
            .init(down: false, point: point, clickCount: 1, windowID: windowID),
        ], "window-local point, addressed to the window")
        XCTAssertEqual(poster.pauses, [CGEventInput.clickHoldUs])
    }

    /// A held touch gives the front back to the user's app, and the mirror then
    /// drops clicks until it is told it is active: each gesture says so first.
    func testEveryWindowClickFollowsAFocusRecord() {
        let gestures: [(String, (InputSimulation) -> String?)] = [
            ("tap", { $0.tap(x: 10, y: 20, cursorMode: nil) }),
            ("doubleTap", { $0.doubleTap(x: 10, y: 20, cursorMode: nil) }),
            ("longPress", { $0.longPress(x: 10, y: 20, durationMs: 800, cursorMode: nil) }),
            ("escapeClick", { $0.escapeClick()(CGPoint(x: 110, y: 70)); return nil }),
        ]
        for (name, gesture) in gestures {
            let poster = RecordingWindowPoster()
            XCTAssertNil(gesture(makeInput(poster: poster)), name)
            XCTAssertEqual(poster.keyFocusWindows, [windowID], name)
            XCTAssertEqual(poster.buttonsBeforeFocus, [0], "\(name): before the click")
            XCTAssertFalse(poster.buttons.isEmpty, name)
        }
    }

    func testATapWithoutItsFocusRecordIsNotPosted() {
        let poster = RecordingWindowPoster()
        poster.focusSucceeds = false
        XCTAssertEqual(makeInput(poster: poster).tap(x: 10, y: 20, cursorMode: nil),
                       "Could not give 'iphone' input focus. No input was sent.")
        XCTAssertTrue(poster.buttons.isEmpty)
    }

    /// The hold is the `clickHoldUs` setting, whose default is the 50 ms taps are measured with.
    func testATapHoldsForTheClickHoldSetting() {
        XCTAssertEqual(CGEventInput.clickHoldUs, EnvConfig.clickHoldUs)
        XCTAssertEqual(TimingConstants.clickHoldUs, 50_000)
    }

    func testADoubleTapNumbersItsSecondClick() {
        let poster = RecordingWindowPoster()
        XCTAssertNil(makeInput(poster: poster).doubleTap(x: 10, y: 20, cursorMode: nil))
        XCTAssertEqual(poster.buttons.map(\.clickCount), [1, 1, 2, 2])
        XCTAssertEqual(poster.buttons.map(\.down), [true, false, true, false])
    }

    func testALongPressHoldsForItsDuration() {
        let poster = RecordingWindowPoster()
        XCTAssertNil(makeInput(poster: poster).longPress(x: 10, y: 20, durationMs: 800, cursorMode: nil))
        XCTAssertEqual(poster.buttons.map(\.down), [true, false])
        XCTAssertEqual(poster.pauses, [800_000])
    }

    func testWithoutAWindowPosterATapNeedsTheFront() {
        let message = makeInput(poster: nil).tap(x: 200, y: 300, cursorMode: nil)
        XCTAssertNotNil(message, "the HID path refuses a target it cannot bring to the front")
    }

    func testAWindowTheWindowServerDidNotNameKeepsTheHIDPath() {
        let poster = RecordingWindowPoster()
        let message = makeInput(poster: poster, windowID: 0).tap(x: 200, y: 300, cursorMode: nil)
        XCTAssertNotNil(message)
        XCTAssertTrue(poster.buttons.isEmpty, "no window ID, nothing to address")
    }

    /// Drag events and records lose their intermediate points on macOS 26: a
    /// drag stays on the HID path, which needs the front. Refused here, and the
    /// window poster is never used.
    func testADragNeverUsesTheWindowPoster() {
        let poster = RecordingWindowPoster()
        let input = makeInput(poster: poster)
        XCTAssertNotNil(input.drag(fromX: 200, fromY: 600, toX: 200, toY: 200,
                                   durationMs: 300, cursorMode: nil))
        XCTAssertTrue(poster.buttons.isEmpty)
        XCTAssertTrue(poster.keyFocusWindows.isEmpty)
    }

    /// A swipe is scroll events: addressed to the window, they scroll it with
    /// the mirror covered and another app in front (measured on an XR, macOS 26.5).
    /// The window's PID here is one no process has, so the events go nowhere.
    func testASwipeGoesToTheWindowWithoutActivatingTheTarget() {
        let poster = RecordingWindowPoster()
        let bridge = StubBridge()
        bridge.processRunning = false
        bridge.frontmost = false
        bridge.windowInfo = WindowInfo(windowID: windowID, position: CGPoint(x: 100, y: 50),
                                       size: CGSize(width: 410, height: 898), pid: 99_999)
        let input = InputSimulation(bridge: bridge, keyboardLayouts: .usQWERTY,
                                    keyPoster: RecordingKeyPoster(), windowPoster: poster,
                                    macFront: Self.front(owner: 99_999))
        XCTAssertNil(input.swipe(fromX: 200, fromY: 600, toX: 200, toY: 200,
                                 durationMs: 100, cursorMode: nil))
        XCTAssertEqual(poster.keyFocusWindows, [windowID], "one focus record for the gesture")
        XCTAssertFalse(poster.stampedPoints.isEmpty)
        XCTAssertEqual(Set(poster.stampedPoints.map(\.x)), [200])
        XCTAssertEqual(Set(poster.stampedPoints.map(\.y)), [400], "every event at the midpoint")
    }

    /// A Mac whose front window belongs to `owner`; nothing is moved.
    private static func front(owner: pid_t?) -> MacFront {
        MacFront(ownerPID: { owner }, bringForward: { _ in }, pointer: { nil }, movePointer: { _ in })
    }

    func testABackgroundSwipeUsesWindowScrollWithoutActivatingTheTarget() {
        let poster = RecordingWindowPoster()
        let bridge = StubBridge()
        bridge.processRunning = false
        bridge.frontmost = false
        bridge.windowInfo = WindowInfo(windowID: windowID, position: CGPoint(x: 100, y: 50),
                                       size: CGSize(width: 410, height: 898), pid: 99_999)
        let input = InputSimulation(bridge: bridge, keyboardLayouts: .usQWERTY,
                                    keyPoster: RecordingKeyPoster(), windowPoster: poster,
                                    macFront: Self.front(owner: 100))
        XCTAssertNil(input.swipe(fromX: 200, fromY: 600, toX: 200, toY: 200,
                                 durationMs: 300, cursorMode: nil))
        XCTAssertEqual(poster.keyFocusWindows, [windowID], "one focus record for the gesture")
        XCTAssertEqual(poster.positionedPoints, [CGPoint(x: 200, y: 400)], "virtual pointer parked at midpoint")
        XCTAssertFalse(poster.stampedPoints.isEmpty)
        XCTAssertEqual(Set(poster.stampedPoints.map(\.x)), [200])
        XCTAssertEqual(Set(poster.stampedPoints.map(\.y)), [400], "every event at the midpoint")
    }

    func testAPointerPositionRecordThatIsNotPostedSendsNoSwipe() {
        let poster = RecordingWindowPoster()
        poster.positionSucceeds = false
        let error = makeInput(poster: poster).swipe(fromX: 200, fromY: 600, toX: 200, toY: 200,
                                                    durationMs: 300, cursorMode: nil)
        XCTAssertEqual(error, "Could not position 'iphone' pointer. No swipe was sent.")
        XCTAssertEqual(poster.keyFocusWindows, [windowID])
        XCTAssertEqual(poster.positionedPoints, [CGPoint(x: 200, y: 400)])
        XCTAssertTrue(poster.stampedPoints.isEmpty)
    }

    func testSwipesByWindowAllowsBackgroundWhenStampingIsAvailable() {
        XCTAssertTrue(InputSimulation.swipesByWindow(canStamp: true, hidOnly: false,
                                                     windowOwner: windowPID))
        XCTAssertFalse(InputSimulation.swipesByWindow(canStamp: true, hidOnly: false,
                                                      windowOwner: nil))
        XCTAssertFalse(InputSimulation.swipesByWindow(canStamp: true, hidOnly: true,
                                                      windowOwner: windowPID))
        XCTAssertFalse(InputSimulation.swipesByWindow(canStamp: false, hidOnly: false,
                                                      windowOwner: windowPID))
    }

    func testWithoutEventStampingASwipeNeedsTheFront() {
        let poster = RecordingWindowPoster()
        poster.canStampEvents = false
        XCTAssertNotNil(makeInput(poster: poster).swipe(fromX: 200, fromY: 600, toX: 200, toY: 200,
                                                        durationMs: 100, cursorMode: nil))
        XCTAssertTrue(poster.stampedPoints.isEmpty)
    }

    // MARK: - Keys

    func testKeysGoToTheTargetProcessAfterOneKeyFocusRecord() {
        let poster = RecordingWindowPoster()
        let keys = RecordingKeyPoster()
        let input = makeInput(poster: poster, keys: keys)

        XCTAssertTrue(input.pressKey(keyName: "return", modifiers: []).success)
        XCTAssertTrue(input.typeText("ab").success)

        XCTAssertEqual(poster.keyFocusWindows, [windowID, windowID], "one focus record per call")
        XCTAssertEqual(keys.targets, [windowPID, windowPID, windowPID])
    }

    func testAKeyFocusRecordThatIsNotPostedSendsNoKeys() {
        let poster = RecordingWindowPoster()
        poster.focusSucceeds = false
        let keys = RecordingKeyPoster()

        let result = makeInput(poster: poster, keys: keys).pressKey(keyName: "return", modifiers: [])

        XCTAssertFalse(result.success)
        XCTAssertEqual(result.error, "Could not give 'iphone' keyboard focus. No input was sent.")
        XCTAssertTrue(keys.targets.isEmpty)
    }

    func testWithoutAWindowPosterKeysNeedTheFront() {
        let keys = RecordingKeyPoster()
        let result = makeInput(poster: nil, keys: keys).pressKey(keyName: "return", modifiers: [])
        XCTAssertFalse(result.success, "the HID path refuses a target it cannot bring to the front")
        XCTAssertTrue(keys.targets.isEmpty)
    }

    // MARK: - Live entry points

    func testTheSkyLightEntryPointsResolveOnThisMac() {
        XCTAssertNotNil(SkyLightWindowPoster.live,
                        "SLPSPostEventRecordTo and GetProcessForPID must resolve on supported macOS")
    }

    /// `test`, `compile` and `record` build their input through this factory,
    /// so the CLI posts to the window exactly like the MCP server does, on the
    /// macOS versions `WindowInputPolicy` allows.
    func testEveryMirrorEntryPointFollowsTheWindowInputPolicy() {
        let poster = IPhoneMirroringTarget.input(bridge: MirroringBridge(), launchPolicy: nil).windowPoster
        XCTAssertEqual(poster != nil, WindowInputPolicy.live.usesWindow)
    }
}
