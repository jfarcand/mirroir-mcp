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
// ABOUTME: Test doubles for the viewer's frame stream: synthetic BGRA frames, a locked window bridge, a scripted capture opener.
// ABOUTME: The opener stands in for ScreenCaptureKit, whose start refusals and stops cannot be provoked on demand.

import CoreGraphics
import CoreVideo
import Foundation
import XCTest
@testable import mirroir_mcp

/// Synthetic frames for the encoder and geometry tests.
enum WindowFrameFixtures {
    enum FixtureError: Error { case pixelBufferCreation(CVReturn) }

    /// A BGRA buffer filled with `shade` (with a diagonal stripe, so the
    /// encoder sees structure), IOSurface-backed like ScreenCaptureKit's.
    static func pixelBuffer(width: Int, height: Int, shade: UInt8 = 0x80) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer)
        guard status == kCVReturnSuccess, let buffer else { throw FixtureError.pixelBufferCreation(status) }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            for row in 0..<height {
                for column in 0..<width {
                    let offset = row * rowBytes + column * 4
                    let stripe: UInt8 = (row + column) % 16 < 8 ? 0x30 : 0
                    bytes[offset] = shade &+ stripe
                    bytes[offset + 1] = shade
                    bytes[offset + 2] = 0xFF &- shade
                    bytes[offset + 3] = 0xFF
                }
            }
        }
        return buffer
    }

    static func frame(width: Int, height: Int, sequence: UInt64, shade: UInt8 = 0x80,
                      windowSize: CGSize? = nil, windowID: CGWindowID = 7) throws -> WindowFrame {
        WindowFrame(pixelBuffer: try pixelBuffer(width: width, height: height, shade: shade),
                    pixelWidth: width, pixelHeight: height, windowID: windowID,
                    windowSize: windowSize ?? CGSize(width: Double(width) / 2, height: Double(height) / 2),
                    dirtyRects: [RFBRect(x: 0, y: 0, width: width, height: height)],
                    sequence: sequence, deliveredAt: sequence * 33_000_000)
    }
}

/// A window bridge whose window the test changes while the stream polls it.
final class LockedWindowBridge: WindowBridging, @unchecked Sendable {
    private let lock = NSLock()
    private var info: WindowInfo?
    let targetName = "iphone"

    init(windowID: CGWindowID = 11, size: CGSize = CGSize(width: 300, height: 650)) {
        info = WindowInfo(windowID: windowID, position: .zero, size: size, pid: 1)
    }

    func setWindow(_ windowID: CGWindowID?, size: CGSize = CGSize(width: 300, height: 650)) {
        lock.withLock {
            info = windowID.map { WindowInfo(windowID: $0, position: .zero, size: size, pid: 1) }
        }
    }

    func findProcess() -> NSRunningApplication? { nil }
    func getWindowInfo() -> WindowInfo? { lock.withLock { info } }
    private var state: WindowState = .connected

    /// What `getState` answers from now on.
    func setState(_ next: WindowState) { lock.withLock { state = next } }

    func getState() -> WindowState { lock.withLock { state } }
    func getOrientation() -> DeviceOrientation? { .portrait }
    func activate() {}
    func isFrontmost() -> Bool { true }
}

/// Stands in for ScreenCaptureKit: records every open, resize and stop, and
/// answers opens from a script (refusals first, then running). The session's
/// size is the window's size times `scale`, as ScreenCaptureKit's would be.
final class ScriptedCaptureOpener: WindowCaptureSessionOpening, @unchecked Sendable {

    final class Session: WindowCaptureSession, @unchecked Sendable {
        let windowID: CGWindowID
        let callbacks: WindowCaptureCallbacks
        let queue: DispatchQueue
        private let owner: ScriptedCaptureOpener
        private(set) var stopped = false

        init(windowID: CGWindowID, callbacks: WindowCaptureCallbacks, queue: DispatchQueue,
             owner: ScriptedCaptureOpener) {
            self.windowID = windowID
            self.callbacks = callbacks
            self.queue = queue
            self.owner = owner
        }

        func resize() -> WindowCaptureOpening {
            owner.record("resize \(windowID)")
            let size = owner.pixelSize()
            return .running(pixelWidth: size.0, pixelHeight: size.1)
        }

        func stop() {
            stopped = true
            owner.record("stop \(windowID)")
        }

        /// Deliver a sample the way ScreenCaptureKit would: on the session's queue.
        func emit(_ status: CapturedWindowSample.Status, width: Int, height: Int, dirty: [CGRect]? = nil) throws {
            let buffer = try WindowFrameFixtures.pixelBuffer(width: width, height: height)
            let sample = CapturedWindowSample(status: status, pixelBuffer: buffer, dirtyRects: dirty)
            queue.async { [callbacks] in callbacks.sample(sample) }
        }
    }

    private let lock = NSLock()
    private var refusalsLeft: Int
    private let refusalIsBrief: Bool
    private var events: [String] = []
    private var sessions: [Session] = []
    private let bridge: LockedWindowBridge
    let scale: Double

    init(bridge: LockedWindowBridge, refusals: Int = 0, refusalIsBrief: Bool = true, scale: Double = 2) {
        self.bridge = bridge
        self.refusalsLeft = refusals
        self.refusalIsBrief = refusalIsBrief
        self.scale = scale
    }

    func record(_ event: String) { lock.withLock { events.append(event) } }
    var log: [String] { lock.withLock { events } }
    var lastSession: Session? { lock.withLock { sessions.last } }

    func pixelSize() -> (Int, Int) {
        let size = bridge.getWindowInfo()?.size ?? .zero
        return (Int(size.width * scale), Int(size.height * scale))
    }

    func open(windowID: CGWindowID, maxFps: Int, queue: DispatchQueue,
              callbacks: WindowCaptureCallbacks) -> (session: (any WindowCaptureSession)?, answer: WindowCaptureOpening) {
        let refuse: Bool = lock.withLock {
            guard refusalsLeft > 0 else { return false }
            refusalsLeft -= 1
            return true
        }
        record(refuse ? "refuse \(windowID)" : "open \(windowID)")
        if refuse { return (nil, .failed("Failed to start stream", isBrief: refusalIsBrief)) }
        let session = Session(windowID: windowID, callbacks: callbacks, queue: queue, owner: self)
        lock.withLock { sessions.append(session) }
        let size = pixelSize()
        return (session, .running(pixelWidth: size.0, pixelHeight: size.1))
    }
}

/// Collects what one subscriber receives.
final class FrameEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [WindowStreamState] = []
    private var frames: [WindowFrame] = []

    func record(_ event: WindowFrameEvent) {
        lock.withLock {
            switch event {
            case .state(let state): states.append(state)
            case .frame(let frame): frames.append(frame)
            }
        }
    }

    var receivedStates: [WindowStreamState] { lock.withLock { states } }
    var receivedFrames: [WindowFrame] { lock.withLock { frames } }

    /// Wait until `condition` holds, polling; false on timeout.
    func waitUntil(timeout: TimeInterval = 5, _ condition: (FrameEventRecorder) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition(self) { return true }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return condition(self)
    }
}
