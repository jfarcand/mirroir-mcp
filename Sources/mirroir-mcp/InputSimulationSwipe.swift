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
// ABOUTME: Swipe for InputSimulation: window-addressed trackpad scroll when stamping is available, HID fallback otherwise.
// ABOUTME: Window-addressed swipes park the virtual pointer at the gesture midpoint without taking macOS focus or moving the cursor.

import CoreGraphics
import Foundation
import HelperLib

/// Which path a swipe takes, for the calls inside one scope.
enum SwipeRoute {
    /// When true, swipes skip the window path and go through HID, taking the
    /// front app for the gesture and handing it back after.
    @TaskLocal static var hidOnly = false
}

extension InputSimulation {

    /// Settle delay after positioning the virtual pointer before sending scroll frames.
    private static let pointerParkSettleUs: UInt32 = 30_000

    /// Swipe from one point to another relative to the target window.
    /// Returns nil on success, or an error message on failure.
    func swipe(fromX: Double, fromY: Double, toX: Double, toY: Double,
               durationMs: Int = 300, cursorMode override: CursorMode? = nil) -> String? {
        let byWindow = Self.swipesByWindow(
            canStamp: windowPoster?.canStampEvents == true, hidOnly: SwipeRoute.hidOnly,
            windowOwner: bridge.getWindowInfo()?.pid)
        let handback = byWindow ? FrontHandback.nothing(macFront) : beginFrontHandback()
        defer { handback.finish(targetPID: targetPID) }
        if windowPoster != nil, !byWindow {
            DebugLog.log("swipe", "HID: window swipe disabled"
                + "\(SwipeRoute.hidOnly ? " (HID only asked)" : ""); the front app is taken and handed back")
        }
        let prep = preparePointingInput(tag: "swipe", x: fromX, y: fromY, byWindow: byWindow)
        guard let prepInfo = prep.info else { return prep.error ?? "Unknown error" }

        let bounded = windowContaining(
            points: [CGPoint(x: fromX, y: fromY), CGPoint(x: toX, y: toY)],
            info: prepInfo, tag: "swipe")
        guard var info = bounded.info else { return bounded.error ?? "Unknown error" }

        if let poster = prep.windowPoster {
            return swipeByWindow(poster, in: info, fromX: fromX, fromY: fromY,
                                 toX: toX, toY: toY, durationMs: durationMs)
        }

        // After a focus switch, the window is frontmost but not the "key window"
        // for scroll input. Re-query window info AFTER activation to get fresh
        // coordinates, then warp the cursor into the content area. The cursor
        // warp + MayBegin priming in CGEventInput.swipe() engages the scroll
        // subsystem. No click needed — a click risks hitting the title bar or
        // triggering an unwanted iOS action.
        if prep.focusChanged {
            usleep(EnvConfig.spaceSwitchSettleUs)
            if let freshInfo = bridge.getWindowInfo() {
                info = freshInfo
                DebugLog.log("swipe", "re-queried window after focus change: (\(Int(info.position.x)),\(Int(info.position.y)))")
            }
        }

        let saved = saveCursor(mode: override)
        defer { restoreCursor(saved) }

        let startX = Double(info.position.x) + fromX
        let startY = Double(info.position.y) + fromY
        let endX = Double(info.position.x) + toX
        let endY = Double(info.position.y) + toY

        DebugLog.log("swipe", "from=(\(fromX),\(fromY))->(\(toX),\(toY)) screen=(\(Int(startX)),\(Int(startY)))->(\(Int(endX)),\(Int(endY))) duration=\(durationMs)ms")

        let result = CGEventInput.swipe(
            from: CGPoint(x: startX, y: startY),
            to: CGPoint(x: endX, y: endY),
            durationMs: durationMs,
            pace: Self.dragPace
        )
        DebugLog.log("swipe", "CGEvent=\(result ? "OK" : "FAILED")")
        guard result else { return "CGEvent swipe failed" }
        return checkLivenessAfter(tag: "swipe", action: "The swipe")
    }

    /// Whether a swipe goes to the window without taking the Mac's front:
    /// true whenever the target can stamp window-addressed events and HID was not forced,
    /// regardless of whether the target is frontmost.
    static func swipesByWindow(canStamp: Bool, hidOnly: Bool, windowOwner: pid_t?) -> Bool {
        canStamp && !hidOnly && windowOwner != nil
    }

    /// A viewer swipe replays the person's own drag; an agent's keeps the
    /// pace whose distance was measured.
    static var dragPace: SwipeDragPace {
        ViewerCallScope.current == nil ? .measured : .asRequested
    }

    /// Send the swipe's scroll events to the window's process, each addressed to
    /// the window at the gesture's midpoint, after one key-focus record and a
    /// middle-button pointer positioning record pair.
    private func swipeByWindow(_ poster: any WindowEventPosting, in info: WindowInfo,
                               fromX: Double, fromY: Double, toX: Double, toY: Double,
                               durationMs: Int) -> String? {
        guard poster.focusKeys(in: info) else {
            DebugLog.log("swipe", "REJECTED: key focus record not posted")
            return "Could not give '\(bridge.targetName)' input focus. No swipe was sent."
        }
        let midpoint = CGPoint(x: (fromX + toX) / 2, y: (fromY + toY) / 2)
        guard poster.positionPointer(at: midpoint, in: info) else {
            DebugLog.log("swipe", "REJECTED: virtual pointer positioning record not posted")
            return "Could not position '\(bridge.targetName)' pointer. No swipe was sent."
        }
        poster.pause(microseconds: Self.pointerParkSettleUs)
        let screen = { (x: Double, y: Double) in
            CGPoint(x: Double(info.position.x) + x, y: Double(info.position.y) + y)
        }
        DebugLog.log("swipe", "from=(\(fromX),\(fromY))->(\(toX),\(toY)) window \(info.windowID) duration=\(durationMs)ms; front app untouched")
        let result = CGEventInput.swipe(
            from: screen(fromX, fromY), to: screen(toX, toY), durationMs: durationMs,
            pace: Self.dragPace, targetPID: info.pid,
            stamp: { poster.stamp($0, at: midpoint, in: info) })
        DebugLog.log("swipe", "window events=\(result ? "OK" : "FAILED")")
        guard result else { return "Window swipe failed" }
        return checkLivenessAfter(tag: "swipe", action: "The swipe")
    }
}
