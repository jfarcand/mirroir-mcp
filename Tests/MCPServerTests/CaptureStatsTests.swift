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
// ABOUTME: Tests for CaptureStats and ScreenCapture's accounting of ScreenCaptureKit vs CLI-fallback captures.
// ABOUTME: Pins the `capture: sck=N fallback=M` summary line `mirroir test` prints for CI to assert on.

import CoreGraphics
import Foundation
import XCTest
@testable import mirroir_mcp

/// A provider that always answers with the same reply.
private struct FixedProvider: WindowImageProviding {
    let reply: WindowImageReply

    func captureWindowImage(
        windowID: CGWindowID, windowFrame: CGRect, reply: @escaping @Sendable (WindowImageReply) -> Void
    ) {
        reply(self.reply)
    }
}

/// A bridge with a fixed window that records activation, which only the
/// `screencapture` CLI fallback performs.
private final class ActivationRecordingBridge: WindowBridging, @unchecked Sendable {
    let targetName = "capture-stats"
    private let windowID: CGWindowID
    private let lock = NSLock()
    private var activations = 0

    init(windowID: CGWindowID) {
        self.windowID = windowID
    }

    var activationCount: Int { lock.withLock { activations } }

    func findProcess() -> NSRunningApplication? { nil }
    func getWindowInfo() -> WindowInfo? {
        // A 1x1 region keeps the CLI fallback's region capture trivial.
        WindowInfo(windowID: windowID, position: .zero,
                   size: CGSize(width: 1, height: 1), pid: 0)
    }
    func getState() -> WindowState { .connected }
    func getOrientation() -> DeviceOrientation? { .portrait }
    func activate() { lock.withLock { activations += 1 } }
}

final class CaptureStatsTests: XCTestCase {

    func testFreshStatsSummarizeToZero() {
        let line = CaptureStats().snapshot().summaryLine
        XCTAssertEqual(line, "capture: sck=0 fallback=0")
    }

    func testSummaryListsFallbackReasonsInDeclarationOrder() {
        let stats = CaptureStats()
        stats.recordSCK()
        stats.recordSCK()
        stats.recordFallback(.timedOut)
        stats.recordFallback(.handlerDropped)
        stats.recordFallback(.handlerDropped)

        let snapshot = stats.snapshot()
        XCTAssertEqual(snapshot.sck, 2)
        XCTAssertEqual(snapshot.fallback, 3)
        XCTAssertEqual(snapshot.summaryLine,
                       "capture: sck=2 fallback=3 (handler_dropped=2, timeout=1)")
    }

    func testScreenCaptureKitImageCountsAsSCKWithoutActivation() {
        let stats = CaptureStats()
        let bridge = ActivationRecordingBridge(windowID: 7)
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let capture = ScreenCapture(
            bridge: bridge, windowImages: FixedProvider(reply: .image(png)), stats: stats)

        let result = capture.captureWithInfo()

        XCTAssertEqual(result?.data, png)
        XCTAssertEqual(stats.snapshot(), CaptureStatsSnapshot(sck: 1, fallbackReasons: [:]))
        XCTAssertEqual(bridge.activationCount, 0, "an SCK capture never steals focus")
    }

    /// A capture is a read: when ScreenCaptureKit can't answer, the user's front
    /// window stays where it is and the capture reports no image.
    func testScreenCaptureKitFailureCountsAsFallbackAndKeepsTheFront() {
        let stats = CaptureStats()
        let bridge = ActivationRecordingBridge(windowID: 7)
        let capture = ScreenCapture(
            bridge: bridge, windowImages: FixedProvider(reply: .windowNotShareable), stats: stats, displayAsleep: { false })

        XCTAssertNil(capture.captureWithInfo())

        XCTAssertEqual(stats.snapshot(),
                       CaptureStatsSnapshot(sck: 0, fallbackReasons: [.windowNotShareable: 1]))
        XCTAssertEqual(bridge.activationCount, 0, "a read never takes the front")
    }

    func testMissingWindowIDSkipsScreenCaptureKitAndCountsFallback() {
        let stats = CaptureStats()
        let bridge = ActivationRecordingBridge(windowID: 0)
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let capture = ScreenCapture(
            bridge: bridge, windowImages: FixedProvider(reply: .image(png)), stats: stats)

        _ = capture.captureWithInfo()

        XCTAssertEqual(stats.snapshot(),
                       CaptureStatsSnapshot(sck: 0, fallbackReasons: [.noWindowID: 1]))
    }

    /// A region capture holds whatever covers the target. The test bridge's
    /// window has no owner PID, so the window server never reports it in front:
    /// the fallback returns nothing rather than another window's pixels.
    func testARegionIsNeverCapturedWhileTheTargetIsNotInFront() {
        let bridge = ActivationRecordingBridge(windowID: 0)
        let capture = ScreenCapture(
            bridge: bridge, windowImages: FixedProvider(reply: .image(Data([0x89]))), stats: CaptureStats(), displayAsleep: { false })

        XCTAssertFalse(bridge.isFrontmost())
        XCTAssertNil(capture.captureWithInfo())
        XCTAssertEqual(bridge.activationCount, 1, "the fallback still tries to bring it forward")
    }

    // MARK: - Why a capture returned nothing

    /// check_health reads this to tell "Screen Recording is off" apart from a
    /// capture that failed with the grant in place (mirroir-mcp#99).
    func testANoImageReadWithTheTargetBehindRecordsWhyScreenCaptureKitFailed() {
        let stats = CaptureStats()
        let capture = ScreenCapture(
            bridge: ActivationRecordingBridge(windowID: 7),
            windowImages: FixedProvider(reply: .windowNotShareable), stats: stats, displayAsleep: { false })

        XCTAssertNil(capture.captureWithInfo())

        XCTAssertEqual(stats.lastMiss(), .targetNotInFront(.windowNotShareable))
    }

    /// A sleeping display composites no window: the capture names it, and
    /// never brings the target forward for a fallback that cannot work.
    func testANoImageReadWhileEveryDisplaySleepsNamesTheSleep() {
        let stats = CaptureStats()
        let bridge = ActivationRecordingBridge(windowID: 0)
        let capture = ScreenCapture(
            bridge: bridge, windowImages: FixedProvider(reply: .failed("-3811")), stats: stats,
            displayAsleep: { true })

        XCTAssertNil(capture.captureWithInfo())

        XCTAssertEqual(stats.lastMiss(), .displayAsleep(.noWindowID))
        XCTAssertEqual(bridge.activationCount, 0, "nothing is activated while the display sleeps")
    }

    func testAnImageWhileTheDisplaySleepsIsStillUsed() {
        let png = Data([0x89, 0x50])
        let capture = ScreenCapture(
            bridge: ActivationRecordingBridge(windowID: 7), windowImages: FixedProvider(reply: .image(png)),
            stats: CaptureStats(), displayAsleep: { true })

        XCTAssertEqual(capture.captureWithInfo()?.data, png)
    }

    func testAnImageClearsTheLastMiss() {
        let stats = CaptureStats()
        stats.recordMiss(.noWindow)
        let capture = ScreenCapture(
            bridge: ActivationRecordingBridge(windowID: 7),
            windowImages: FixedProvider(reply: .image(Data([0x89, 0x50]))), stats: stats)

        XCTAssertNotNil(capture.captureWithInfo())

        XCTAssertNil(stats.lastMiss())
    }

    func testNoWindowIsRecordedAsSuch() {
        let stats = CaptureStats()
        let capture = ScreenCapture(
            bridge: WindowlessBridge(), windowImages: FixedProvider(reply: .image(Data([0x89]))),
            stats: stats)

        XCTAssertNil(capture.captureWithInfo())

        XCTAssertEqual(stats.lastMiss(), .noWindow)
        XCTAssertEqual(stats.snapshot(), CaptureStatsSnapshot(sck: 0, fallbackReasons: [:]))
    }
}

/// A bridge whose target has no window.
private struct WindowlessBridge: WindowBridging {
    let targetName = "windowless"
    func findProcess() -> NSRunningApplication? { nil }
    func getWindowInfo() -> WindowInfo? { nil }
    func getState() -> WindowState { .noWindow }
    func getOrientation() -> DeviceOrientation? { nil }
    func activate() {}
}
