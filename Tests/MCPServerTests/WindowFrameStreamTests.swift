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
// ABOUTME: Tests for WindowFrameStream's lifecycle against a scripted capture: reference counting, delivery, resize, switch.
// ABOUTME: Also pins the -3811 brief-refusal retry, backoff after failures, a stream that stops by itself, and a vanished window.

import CoreGraphics
import Foundation
import XCTest
@testable import mirroir_mcp

final class WindowFrameStreamTests: XCTestCase {

    private func makeStream(_ opener: ScriptedCaptureOpener, bridge: LockedWindowBridge) -> WindowFrameStream {
        WindowFrameStream(bridge: bridge, opener: opener, maxFps: 30, pollInterval: .milliseconds(20),
                          restartBaseDelay: 0.05, restartMaxDelay: 0.2, briefAttempts: 3, briefDelay: 0.01)
    }

    private let portrait = WindowStreamState.streaming(windowID: 11, pixelWidth: 600, pixelHeight: 1300)

    func testFirstSubscriberStartsTheStreamAndTheLastStopsIt() {
        let bridge = LockedWindowBridge()
        let opener = ScriptedCaptureOpener(bridge: bridge)
        let stream = makeStream(opener, bridge: bridge)
        let first = FrameEventRecorder()
        let second = FrameEventRecorder()
        XCTAssertEqual(stream.state, .stopped)

        let one = stream.subscribe(first.record)
        XCTAssertTrue(first.waitUntil { $0.receivedStates.last == self.portrait })
        let two = stream.subscribe(second.record)
        XCTAssertTrue(second.waitUntil { $0.receivedStates.last == self.portrait })
        XCTAssertEqual(opener.log, ["open 11"], "one stream for every subscriber")

        stream.unsubscribe(one)
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(opener.log, ["open 11"], "a subscriber remains")
        stream.unsubscribe(two)
        XCTAssertTrue(second.waitUntil { _ in stream.state == .stopped })
        XCTAssertEqual(opener.log, ["open 11", "stop 11"])
        XCTAssertNil(stream.latestFrame)
    }

    func testCompleteFramesAreDeliveredIdleAndStaleOnesAreNot() throws {
        let bridge = LockedWindowBridge()
        let opener = ScriptedCaptureOpener(bridge: bridge)
        let stream = makeStream(opener, bridge: bridge)
        let recorder = FrameEventRecorder()
        let subscription = stream.subscribe(recorder.record)
        defer { stream.unsubscribe(subscription) }
        XCTAssertTrue(recorder.waitUntil { $0.receivedStates.last == self.portrait })
        let session = try XCTUnwrap(opener.lastSession)

        try session.emit(.complete, width: 600, height: 1300)
        try session.emit(.idle, width: 600, height: 1300)
        try session.emit(.other, width: 600, height: 1300)
        try session.emit(.complete, width: 400, height: 400)
        try session.emit(.complete, width: 600, height: 1300, dirty: [CGRect(x: 10.5, y: 20, width: 30, height: 2000)])
        XCTAssertTrue(recorder.waitUntil { $0.receivedFrames.count == 2 })
        Thread.sleep(forTimeInterval: 0.05)

        let frames = recorder.receivedFrames
        XCTAssertEqual(frames.map(\.sequence), [1, 2])
        XCTAssertEqual(frames[0].windowID, 11)
        XCTAssertEqual(frames[0].windowSize, CGSize(width: 300, height: 650))
        XCTAssertEqual(frames[0].dirtyRects, [RFBRect(x: 0, y: 0, width: 600, height: 1300)])
        XCTAssertEqual(frames[1].dirtyRects, [RFBRect(x: 10, y: 20, width: 31, height: 1280)])
        XCTAssertEqual(stream.latestFrame?.sequence, 2)
        let counters = stream.counters
        XCTAssertEqual(counters.delivered, 2)
        XCTAssertEqual(counters.idle, 1)
        XCTAssertEqual(counters.incomplete, 1)
        XCTAssertEqual(counters.staleSize, 1)
    }

    func testLateSubscriberIsGreetedWithTheLatestFrame() throws {
        let bridge = LockedWindowBridge()
        let opener = ScriptedCaptureOpener(bridge: bridge)
        let stream = makeStream(opener, bridge: bridge)
        let early = FrameEventRecorder()
        let subscription = stream.subscribe(early.record)
        defer { stream.unsubscribe(subscription) }
        XCTAssertTrue(early.waitUntil { $0.receivedStates.last == self.portrait })
        try XCTUnwrap(opener.lastSession).emit(.complete, width: 600, height: 1300)
        XCTAssertTrue(early.waitUntil { $0.receivedFrames.count == 1 })

        let late = FrameEventRecorder()
        let lateSubscription = stream.subscribe(late.record)
        defer { stream.unsubscribe(lateSubscription) }
        XCTAssertTrue(late.waitUntil { $0.receivedFrames.count == 1 })
        XCTAssertEqual(late.receivedStates, [portrait], "the state comes before the frame")
        XCTAssertEqual(late.receivedFrames.first?.sequence, 1)
    }

    func testResizeOfTheSameWindowUpdatesTheCapture() throws {
        let bridge = LockedWindowBridge()
        let opener = ScriptedCaptureOpener(bridge: bridge)
        let stream = makeStream(opener, bridge: bridge)
        let recorder = FrameEventRecorder()
        let subscription = stream.subscribe(recorder.record)
        defer { stream.unsubscribe(subscription) }
        XCTAssertTrue(recorder.waitUntil { $0.receivedStates.last == self.portrait })

        bridge.setWindow(11, size: CGSize(width: 650, height: 300))
        let landscape = WindowStreamState.streaming(windowID: 11, pixelWidth: 1300, pixelHeight: 600)
        XCTAssertTrue(recorder.waitUntil { $0.receivedStates.last == landscape })
        XCTAssertEqual(opener.log, ["open 11", "resize 11"])

        let session = try XCTUnwrap(opener.lastSession)
        try session.emit(.complete, width: 600, height: 1300)
        try session.emit(.complete, width: 1300, height: 600)
        XCTAssertTrue(recorder.waitUntil { $0.receivedFrames.count == 1 })
        XCTAssertEqual(recorder.receivedFrames.first?.windowSize, CGSize(width: 650, height: 300))
        XCTAssertEqual(stream.counters.staleSize, 1, "the frame in flight across the resize is dropped")
    }

    func testTargetSwitchRestartsAndIgnoresTheOldCapture() throws {
        let bridge = LockedWindowBridge()
        let opener = ScriptedCaptureOpener(bridge: bridge)
        let stream = makeStream(opener, bridge: bridge)
        let recorder = FrameEventRecorder()
        let subscription = stream.subscribe(recorder.record)
        defer { stream.unsubscribe(subscription) }
        XCTAssertTrue(recorder.waitUntil { $0.receivedStates.last == self.portrait })
        let old = try XCTUnwrap(opener.lastSession)

        bridge.setWindow(12)
        XCTAssertTrue(recorder.waitUntil {
            $0.receivedStates.last == .streaming(windowID: 12, pixelWidth: 600, pixelHeight: 1300)
        })
        XCTAssertEqual(opener.log, ["open 11", "stop 11", "open 12"])
        try old.emit(.complete, width: 600, height: 1300)
        try XCTUnwrap(opener.lastSession).emit(.complete, width: 600, height: 1300)
        XCTAssertTrue(recorder.waitUntil { $0.receivedFrames.count == 1 })
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(recorder.receivedFrames.map(\.windowID), [12])
    }

    func testVanishedWindowIsReportedAndTheStreamReopensWhenItReturns() {
        let bridge = LockedWindowBridge()
        let opener = ScriptedCaptureOpener(bridge: bridge)
        let stream = makeStream(opener, bridge: bridge)
        let recorder = FrameEventRecorder()
        let subscription = stream.subscribe(recorder.record)
        defer { stream.unsubscribe(subscription) }
        XCTAssertTrue(recorder.waitUntil { $0.receivedStates.last == self.portrait })

        bridge.setWindow(nil)
        XCTAssertTrue(recorder.waitUntil { $0.receivedStates.last == .noWindow })
        XCTAssertNil(stream.latestFrame)
        bridge.setWindow(11)
        XCTAssertTrue(recorder.waitUntil { $0.receivedStates.last == self.portrait })
        XCTAssertEqual(opener.log, ["open 11", "stop 11", "open 11"])
    }

    func testBriefStartRefusalIsRetriedWithinOneAttempt() {
        let bridge = LockedWindowBridge()
        let opener = ScriptedCaptureOpener(bridge: bridge, refusals: 2)
        let stream = makeStream(opener, bridge: bridge)
        let recorder = FrameEventRecorder()
        let subscription = stream.subscribe(recorder.record)
        defer { stream.unsubscribe(subscription) }
        XCTAssertTrue(recorder.waitUntil { $0.receivedStates.last == self.portrait })
        XCTAssertEqual(opener.log, ["refuse 11", "refuse 11", "open 11"])
        XCTAssertFalse(recorder.receivedStates.contains { if case .failed = $0 { return true } else { return false } })
    }

    func testLastingRefusalIsReportedAndRetriedAfterABackoff() {
        let bridge = LockedWindowBridge()
        let opener = ScriptedCaptureOpener(bridge: bridge, refusals: 2, refusalIsBrief: false)
        let stream = makeStream(opener, bridge: bridge)
        let recorder = FrameEventRecorder()
        let subscription = stream.subscribe(recorder.record)
        defer { stream.unsubscribe(subscription) }
        XCTAssertTrue(recorder.waitUntil { $0.receivedStates.last == self.portrait })
        XCTAssertEqual(opener.log, ["refuse 11", "refuse 11", "open 11"])
        XCTAssertTrue(recorder.receivedStates.contains(.failed(.startRefused("Failed to start stream"))))
        XCTAssertEqual(stream.counters.failures, 2)
    }

    func testStreamThatStopsByItselfIsRestarted() throws {
        let bridge = LockedWindowBridge()
        let opener = ScriptedCaptureOpener(bridge: bridge)
        let stream = makeStream(opener, bridge: bridge)
        let recorder = FrameEventRecorder()
        let subscription = stream.subscribe(recorder.record)
        defer { stream.unsubscribe(subscription) }
        XCTAssertTrue(recorder.waitUntil { $0.receivedStates.last == self.portrait })

        try XCTUnwrap(opener.lastSession).callbacks.stopped("replayd went away")
        XCTAssertTrue(recorder.waitUntil { $0.receivedStates.contains(.failed(.stoppedWithError("replayd went away"))) })
        XCTAssertTrue(recorder.waitUntil { _ in opener.log == ["open 11", "stop 11", "open 11"] })
        XCTAssertTrue(recorder.waitUntil { $0.receivedStates.last == self.portrait })
    }
}
