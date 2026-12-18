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
// ABOUTME: Captures screenshots of the iPhone Mirroring window, ScreenCaptureKit first then the screencapture CLI.
// ABOUTME: Returns base64-encoded PNG data suitable for MCP image responses.

import CoreGraphics
import Foundation
import HelperLib

/// Captures a target window as a screenshot.
///
/// Capture strategy, in order:
/// 0. ScreenCaptureKit window capture (`ScreenCaptureKitShot`) — reaches the
///    window on any Space without activating it, so it does not steal focus.
/// 1. `screencapture -l <windowID>` (window-ID capture) — needs the window on the
///    current Space, so the target is activated first.
/// 2. `screencapture -R x,y,w,h` (region capture) — for fullscreen / Split View
///    windows where `-l` fails, using the window's known bounds.
///
/// `CGWindowListCreateImage` is unavailable on macOS 15+, which is why the CLI
/// fallback shells out rather than calling it directly.
final class ScreenCapture: Sendable {
    private let bridge: any WindowBridging
    private let windowImages: any WindowImageProviding
    private let stats: CaptureStats
    private let displayAsleep: @Sendable () -> Bool

    init(bridge: any WindowBridging,
         windowImages: any WindowImageProviding = ScreenCaptureKitProvider(),
         stats: CaptureStats = .shared,
         displayAsleep: @escaping @Sendable () -> Bool = DisplaySleep.everyDisplayIsAsleep) {
        self.bridge = bridge
        self.windowImages = windowImages
        self.stats = stats
        self.displayAsleep = displayAsleep
    }

    /// Capture the target window returning both screenshot data and window info.
    /// Single entry point — all other capture methods delegate here.
    func captureWithInfo() -> CaptureResult? {
        guard let info = bridge.getWindowInfo() else {
            stats.recordMiss(.noWindow)
            return nil
        }

        // Strategy 0: ScreenCaptureKit window capture. It reaches the window on
        // any Space, occluded or not, so it needs no activation and never steals
        // the user's focus. Preferred whenever a valid window ID is known.
        var sckFailure = WindowShotFailure.noWindowID
        let shot: WindowShotOutcome = info.windowID == 0
            ? .unavailable(.noWindowID)
            : ScreenCaptureKitShot.capture(windowID: info.windowID, windowFrame: CGRect(origin: info.position, size: info.size),
                                         provider: windowImages)
        switch shot {
        case .captured(let data):
            stats.recordSCK()
            stats.recordCaptured()
            return CaptureResult(data: data, info: info)
        case .unavailable(let reason):
            stats.recordFallback(reason)
            sckFailure = reason
        }

        // A sleeping display composites no window, so the CLI fallback has
        // nothing to read either; say so instead of blaming the window's position.
        if displayAsleep() {
            DebugLog.log("ScreenCapture", "no fallback: every display is asleep")
            stats.recordMiss(.displayAsleep(sckFailure))
            return nil
        }

        // Fallback to the screencapture CLI, which cannot see another Space. A
        // capture is a read and never takes the user's front window, so a known
        // window that isn't in front reports no image. Only a target with no
        // window ID, which ScreenCaptureKit cannot address at all, is activated.
        if info.windowID == 0 {
            bridge.activate()
            usleep(EnvConfig.cursorSettleUs)
        } else if !bridge.isFrontmost() {
            // Recorded, not debug-only: which branch an empty capture took is what
            // a report from a Mac we cannot test on needs to show.
            DebugLog.record("ScreenCapture", "no fallback: '\(bridge.targetName)' (pid \(info.pid), window "
                + "\(info.windowID)) is not in front; ScreenCaptureKit: \(String(describing: sckFailure))")
            stats.recordMiss(.targetNotInFront(sckFailure))
            return nil
        }

        let tempPath = NSTemporaryDirectory()
            + "mirroir-mcp-\(ProcessInfo.processInfo.processIdentifier).png"

        // Strategy 1: window-ID capture (requires valid CGWindowID)
        if info.windowID != 0, let data = captureByWindowID(info.windowID, to: tempPath) {
            stats.recordCaptured()
            return CaptureResult(data: data, info: info)
        }

        // Strategy 2: region capture (handles windowID=0, fullscreen, Split View)
        if info.windowID != 0 {
            DebugLog.log("ScreenCapture",
                "Window-ID capture failed for \(info.windowID), falling back to region capture")
        }
        // A region holds whatever is on top of it. Taps and keys no longer bring
        // the target forward, so a window the user is working in can cover it;
        // reading that window as the target's screen would be a lie.
        guard bridge.isFrontmost() else {
            DebugLog.record("ScreenCapture", "region capture refused: '\(bridge.targetName)' (pid \(info.pid), "
                + "window \(info.windowID)) is not in front; ScreenCaptureKit: \(String(describing: sckFailure))")
            stats.recordMiss(.targetNotInFront(sckFailure))
            return nil
        }
        guard let data = captureByRegion(info, to: tempPath) else {
            DebugLog.record("ScreenCapture", "window-ID and region capture both failed for window "
                + "\(info.windowID); ScreenCaptureKit: \(String(describing: sckFailure))")
            stats.recordMiss(.screencaptureFailed(sckFailure))
            return nil
        }
        stats.recordCaptured()
        return CaptureResult(data: data, info: info)
    }

    /// Capture the target window and return raw PNG data.
    func captureData() -> Data? { captureWithInfo()?.data }

    /// Capture the target window and return base64-encoded PNG.
    func captureBase64() -> String? { captureData()?.base64EncodedString() }

    // Settled capture is a default capability of every ScreenCapturing
    // implementation — see the protocol extension at the bottom of this file.

    // MARK: - Capture strategies

    /// Capture a specific window by its CGWindowID using `screencapture -l`.
    private func captureByWindowID(_ windowID: CGWindowID, to path: String) -> Data? {
        return runScreencapture(
            arguments: ["-l", String(windowID), "-x", "-o", path],
            outputPath: path
        )
    }

    /// Capture a screen region matching the window bounds using `screencapture -R`.
    /// This works for fullscreen and Split View windows where -l fails.
    private func captureByRegion(_ info: WindowInfo, to path: String) -> Data? {
        let region = "\(Int(info.position.x)),\(Int(info.position.y)),"
            + "\(Int(info.size.width)),\(Int(info.size.height))"
        return runScreencapture(
            arguments: ["-R", region, "-x", "-o", path],
            outputPath: path
        )
    }

    /// How long `screencapture` may take before it is stopped.
    private static let screencaptureTimeoutSeconds = 10

    /// Run screencapture with the given arguments and read the output file.
    private func runScreencapture(arguments: [String], outputPath: String) -> Data? {
        guard case .exited(let status, _, _) = ChildProcess.run(
            executable: URL(fileURLWithPath: "/usr/sbin/screencapture"), arguments: arguments,
            timeoutSeconds: Self.screencaptureTimeoutSeconds), status == 0 else { return nil }

        let fileURL = URL(fileURLWithPath: outputPath)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        do {
            return try Data(contentsOf: fileURL)
        } catch {
            DebugLog.log("ScreenCapture", "Failed to read screenshot: \(error)")
            return nil
        }
    }
}

/// Settled capture, available to every `ScreenCapturing` implementation.
///
/// Written against `captureWithInfo()` alone so it needs no cooperation from
/// conformers — real captures and test doubles settle by the same rules.
extension ScreenCapturing {

    /// Capture the target window once the screen has stopped changing.
    ///
    /// `screencapture` returns whatever the window server has already
    /// composited, and during mirroring that lags the device by at least a
    /// frame. A capture taken right after an action therefore shows the
    /// *pre-action* screen, so the action reads as a no-op even though it
    /// registered. Retrying on that false no-op is worse than slow: the first
    /// action did land, so the retry fires on the next screen and mis-taps.
    ///
    /// Capturing until two consecutive frames show identical pixels removes the
    /// ambiguity — a lagged frame differs from its successor, a settled one does
    /// not. A screen that never settles (spinner, video, blinking caret) returns
    /// its most recent frame once `timeoutUs` elapses: a live screen is still a
    /// truthful answer, and only a *stale* one is a lie. A `timeoutUs` of 0
    /// returns the first frame after a single capture.
    func captureSettledWithInfo(
        timeoutUs: UInt32 = EnvConfig.frameSettleTimeoutUs
    ) -> CaptureResult? {
        guard var previous = captureWithInfo() else { return nil }
        guard timeoutUs > 0 else { return previous }
        let deadline = DispatchTime.now().uptimeNanoseconds
            + (UInt64(timeoutUs) * UInt64(NSEC_PER_USEC))

        while DispatchTime.now().uptimeNanoseconds < deadline {
            usleep(EnvConfig.frameSettlePollUs)
            guard let current = captureWithInfo() else { return previous }
            if FrameFingerprint.sameContent(previous.data, current.data) {
                return current
            }
            previous = current
        }

        DebugLog.log("ScreenCapture", "frame did not settle within \(timeoutUs)us")
        return previous
    }
}
