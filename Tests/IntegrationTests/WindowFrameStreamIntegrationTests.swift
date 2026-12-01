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
// ABOUTME: Integration tests for the viewer's frame stream against FakeMirroring's real window through ScreenCaptureKit.
// ABOUTME: Frames arrive non-blank at the window's pixel size, H.264-encode to an IDR, and follow a rotation and a relaunch.

import AppKit
import XCTest
import HelperLib
@testable import mirroir_mcp

final class WindowFrameStreamIntegrationTests: XCTestCase {

    /// How long the stream may take to open and deliver, ScreenCaptureKit's start included.
    private static let streamTimeout: TimeInterval = 20

    /// Fewest distinct colors a sampled grid of a rendered FakeMirroring screen holds.
    private static let minimumDistinctColors = 4

    private var bridge: MirroringBridge!

    override func setUpWithError() throws {
        try super.setUpWithError()
        try IntegrationTestHelper.ensureFakeMirroringRunning()
        bridge = MirroringBridge(bundleID: IntegrationTestHelper.fakeBundleID)
        guard IntegrationTestHelper.ensureWindowReady(bridge: bridge) else {
            throw IntegrationTestError.windowNotCapturable
        }
    }

    override func tearDownWithError() throws {
        try IntegrationTestHelper.ensureFakeMirroringRunning()
        IntegrationTestHelper.ensureWindowReady(bridge: bridge)
        try super.tearDownWithError()
    }

    /// The newest frame `accept` takes, once one arrives within `streamTimeout`.
    private func waitForFrame(_ recorder: FrameEventRecorder, where accept: @escaping (WindowFrame) -> Bool)
        -> WindowFrame? {
        _ = recorder.waitUntil(timeout: Self.streamTimeout) { $0.receivedFrames.contains(where: accept) }
        return recorder.receivedFrames.last(where: accept)
    }

    private func distinctColors(in frame: WindowFrame) -> Int {
        frame.withFrameView { view -> Int in
            var colors = Set<UInt32>()
            for row in stride(from: 0, to: view.height, by: max(view.height / 20, 1)) {
                for column in stride(from: 0, to: view.width, by: max(view.width / 10, 1)) {
                    let pixel = view.rgb(x: column, y: row)
                    colors.insert(UInt32(pixel.red) << 16 | UInt32(pixel.green) << 8 | UInt32(pixel.blue))
                }
            }
            return colors.count
        } ?? 0
    }

    func testStreamDeliversNonBlankFramesOfTheWindowPixelSizeThatEncode() throws {
        let info = try XCTUnwrap(bridge.getWindowInfo())
        let stream = WindowFrameStream(bridge: bridge)
        let recorder = FrameEventRecorder()
        let subscription = stream.subscribe(recorder.record)
        defer { stream.unsubscribe(subscription) }

        let frame = try XCTUnwrap(waitForFrame(recorder) { $0.windowID == info.windowID },
                                  "no frame; states: \(recorder.receivedStates)")
        let scale = frame.backingScale
        XCTAssertTrue(scale >= 1 && scale <= 3, "backing scale \(scale)")
        XCTAssertEqual(Double(frame.pixelWidth), info.size.width * scale, accuracy: 1)
        XCTAssertEqual(Double(frame.pixelHeight), info.size.height * scale, accuracy: 2)
        XCTAssertGreaterThanOrEqual(distinctColors(in: frame), Self.minimumDistinctColors, "blank frame")

        let encoded = EncodedFrameBox()
        let encoder = H264FrameEncoder { encoded.set($0) }
        defer { encoder.invalidate() }
        encoder.encode(frame)
        let output = try XCTUnwrap(encoded.wait(timeout: Self.streamTimeout)).get()
        XCTAssertTrue(output.isKeyframe)
        XCTAssertEqual(Array(H264AnnexB.nalUnitTypes(in: output.annexB).prefix(2)), [7, 8])
    }

    func testStreamFollowsARotationOfTheWindow() throws {
        let info = try XCTUnwrap(bridge.getWindowInfo())
        let stream = WindowFrameStream(bridge: bridge)
        let recorder = FrameEventRecorder()
        let subscription = stream.subscribe(recorder.record)
        defer { stream.unsubscribe(subscription) }
        let before = try XCTUnwrap(waitForFrame(recorder) { $0.windowID == info.windowID })

        XCTAssertTrue(bridge.triggerMenuAction(menu: "Test", item: "Rotate"))
        defer { _ = bridge.triggerMenuAction(menu: "Test", item: "Rotate") }
        let after = try XCTUnwrap(waitForFrame(recorder) { $0.pixelWidth > $0.pixelHeight },
                                  "no landscape frame; states: \(recorder.receivedStates)")
        // The window's frame includes its title bar, so the rotated window is
        // not the old one's sides swapped: compare with the window as it is now.
        let turned = try XCTUnwrap(bridge.getWindowInfo())
        XCTAssertEqual(after.windowID, info.windowID)
        XCTAssertEqual(after.windowSize, turned.size)
        XCTAssertEqual(Double(after.pixelWidth), turned.size.width * before.backingScale, accuracy: 1)
        XCTAssertEqual(Double(after.pixelHeight), turned.size.height * before.backingScale, accuracy: 2)
        XCTAssertGreaterThan(after.sequence, before.sequence)
    }

    func testStreamFollowsARelaunchToTheNewWindow() throws {
        let info = try XCTUnwrap(bridge.getWindowInfo())
        let stream = WindowFrameStream(bridge: bridge)
        let recorder = FrameEventRecorder()
        let subscription = stream.subscribe(recorder.record)
        defer { stream.unsubscribe(subscription) }
        _ = try XCTUnwrap(waitForFrame(recorder) { $0.windowID == info.windowID })

        FakeMirroringTeardown.quitAll()
        XCTAssertTrue(recorder.waitUntil(timeout: Self.streamTimeout) { $0.receivedStates.contains(.noWindow) },
                      "states: \(recorder.receivedStates)")
        try IntegrationTestHelper.ensureFakeMirroringRunning()
        IntegrationTestHelper.ensureWindowReady(bridge: bridge)

        let relaunched = try XCTUnwrap(waitForFrame(recorder) { $0.windowID != info.windowID },
                                       "no frame of the new window; states: \(recorder.receivedStates)")
        XCTAssertGreaterThanOrEqual(distinctColors(in: relaunched), Self.minimumDistinctColors)
    }
}

/// The one encoder output a test waits for.
private final class EncodedFrameBox: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var value: Result<EncodedVideoFrame, VideoEncodingError>?

    func set(_ result: Result<EncodedVideoFrame, VideoEncodingError>) {
        let first: Bool = lock.withLock {
            guard value == nil else { return false }
            value = result
            return true
        }
        if first { semaphore.signal() }
    }

    func wait(timeout: TimeInterval) -> Result<EncodedVideoFrame, VideoEncodingError>? {
        _ = semaphore.wait(timeout: .now() + timeout)
        return lock.withLock { value }
    }
}

/// Collects what one frame stream subscriber receives. Only the newest frames
/// are kept: each one holds a buffer of the capture's small pool, and a
/// recorder holding them all would starve the stream.
private final class FrameEventRecorder: @unchecked Sendable {
    /// Frames kept, well under `TimingConstants.viewerStreamQueueDepth`.
    private static let keptFrames = 2
    private let lock = NSLock()
    private var states: [WindowStreamState] = []
    private var frames: [WindowFrame] = []

    func record(_ event: WindowFrameEvent) {
        lock.withLock {
            switch event {
            case .state(let state): states.append(state)
            case .frame(let frame):
                frames.append(frame)
                if frames.count > Self.keptFrames { frames.removeFirst() }
            }
        }
    }

    var receivedStates: [WindowStreamState] { lock.withLock { states } }
    var receivedFrames: [WindowFrame] { lock.withLock { frames } }

    /// Wait until `condition` holds, polling; false on timeout.
    func waitUntil(timeout: TimeInterval, _ condition: (FrameEventRecorder) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition(self) { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return condition(self)
    }
}
