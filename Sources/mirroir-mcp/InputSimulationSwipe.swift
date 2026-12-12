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
// ABOUTME: Swipe for InputSimulation: to the target's window when it is the front app, otherwise through the HID path.
// ABOUTME: A window-addressed swipe leaves the front app alone; SwipeRoute.hidOnly sends one through HID with the front app handed back.

import CoreGraphics
import Foundation
import HelperLib

/// Which path a swipe takes, for the calls inside one scope.
enum SwipeRoute {
    /// When true, swipes skip the window path and go through HID, taking the
    /// front app for the gesture and handing it back after. Measured on an
    /// iPhone 16 with macOS 27.2.1 (2026-12-11): a window-addressed swipe
    /// reaches the phone only while iPhone Mirroring is the front app, where
    /// taps on that path land either way. A swipe takes the window path only
    /// when the mirror is front, and one that moved nothing there is sent
    /// again this way.
    @TaskLocal static var hidOnly = false
}

extension InputSimulation {

    /// Swipe from one point to another relative to the target window.
    /// Returns nil on success, or an error message on failure.
    func swipe(fromX: Double, fromY: Double, toX: Double, toY: Double,
               durationMs: Int = 300, cursorMode override: CursorMode? = nil) -> String? {
        let handback = beginFrontHandback()
        defer { handback.finish(targetPID: targetPID) }
        let frontOwner = macFront.ownerPID()
        let byWindow = Self.swipesByWindow(
            canStamp: windowPoster?.canStampEvents == true, hidOnly: SwipeRoute.hidOnly,
            frontOwner: frontOwner, windowOwner: bridge.getWindowInfo()?.pid)
        if windowPoster != nil, !byWindow {
            DebugLog.log("swipe", "HID: the target is not the front app (front pid \(frontOwner.map(String.init) ?? "none")"
                + "\(SwipeRoute.hidOnly ? ", HID only asked" : "")); the front app is taken and handed back")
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

    /// Whether a swipe goes to the window without taking the Mac's front: only
    /// when the target already is the front app, because a window-addressed
    /// swipe reaches the phone only then (see `SwipeRoute`). A target behind
    /// another app, such as the browser showing the live viewer, gets the HID
    /// path, which takes the front for the gesture and hands it back.
    static func swipesByWindow(canStamp: Bool, hidOnly: Bool,
                               frontOwner: pid_t?, windowOwner: pid_t?) -> Bool {
        guard canStamp, !hidOnly, let windowOwner else { return false }
        return frontOwner == windowOwner
    }

    /// A viewer swipe replays the person's own drag; an agent's keeps the
    /// pace whose distance was measured.
    static var dragPace: SwipeDragPace {
        ViewerCallScope.current == nil ? .measured : .asRequested
    }

    /// Send the swipe's scroll events to the window's process, each addressed to
    /// the window at the gesture's midpoint, after one key-focus record.
    private func swipeByWindow(_ poster: any WindowEventPosting, in info: WindowInfo,
                               fromX: Double, fromY: Double, toX: Double, toY: Double,
                               durationMs: Int) -> String? {
        guard poster.focusKeys(in: info) else {
            DebugLog.log("swipe", "REJECTED: key focus record not posted")
            return "Could not give '\(bridge.targetName)' input focus. No swipe was sent."
        }
        let midpoint = CGPoint(x: (fromX + toX) / 2, y: (fromY + toY) / 2)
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
