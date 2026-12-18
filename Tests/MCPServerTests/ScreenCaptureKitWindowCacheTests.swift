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
// ABOUTME: Tests the window lookup kept between captures: reused for the same window and frame,
// ABOUTME: dropped on a new frame, window, expiry or failed capture, which then looks the window up again.

import CoreGraphics
import Foundation
import XCTest

@testable import mirroir_mcp

final class ScreenCaptureKitWindowCacheTests: XCTestCase {

    /// A clock the test moves by hand.
    private final class ManualClock: @unchecked Sendable {
        private let lock = NSLock()
        private var seconds: TimeInterval = 100
        var now: TimeInterval { lock.withLock { seconds } }
        func advance(_ by: TimeInterval) { lock.withLock { seconds += by } }
    }

    private let windowID: CGWindowID = 7
    private let frame = CGRect(x: 40, y: 60, width: 326, height: 720)
    private let lifetime: TimeInterval = 5

    private func makeCache(_ clock: ManualClock) -> ScreenCaptureKitWindowCache<String> {
        ScreenCaptureKitWindowCache<String>(lifetime: lifetime, clock: { clock.now })
    }

    func testEmptyCacheHasNoLookup() {
        XCTAssertNil(makeCache(ManualClock()).lookup(windowID: windowID, windowFrame: frame))
    }

    func testSameWindowAndSizeReuseTheLookupWithinItsLifetime() {
        let clock = ManualClock()
        let cache = makeCache(clock)
        cache.store("filter", windowID: windowID, windowFrame: frame)
        clock.advance(lifetime - 0.1)
        XCTAssertEqual(cache.lookup(windowID: windowID, windowFrame: frame), "filter")
    }

    func testLookupExpiresAfterItsLifetime() {
        let clock = ManualClock()
        let cache = makeCache(clock)
        cache.store("filter", windowID: windowID, windowFrame: frame)
        clock.advance(lifetime)
        XCTAssertNil(cache.lookup(windowID: windowID, windowFrame: frame))
    }

    func testRotatedWindowIsLookedUpAgain() {
        let cache = makeCache(ManualClock())
        cache.store("portrait", windowID: windowID, windowFrame: frame)
        let landscape = CGRect(x: frame.minX, y: frame.minY, width: frame.height, height: frame.width)
        XCTAssertNil(cache.lookup(windowID: windowID, windowFrame: landscape))
    }

    func testMovedWindowIsLookedUpAgain() {
        let cache = makeCache(ManualClock())
        cache.store("filter", windowID: windowID, windowFrame: frame)
        XCTAssertNil(cache.lookup(windowID: windowID, windowFrame: frame.offsetBy(dx: 900, dy: 0)))
    }

    func testRelaunchedWindowIsLookedUpAgain() {
        let cache = makeCache(ManualClock())
        cache.store("filter", windowID: windowID, windowFrame: frame)
        XCTAssertNil(cache.lookup(windowID: windowID + 1, windowFrame: frame))
    }

    func testInvalidateForgetsTheLookup() {
        let cache = makeCache(ManualClock())
        cache.store("filter", windowID: windowID, windowFrame: frame)
        cache.invalidate()
        XCTAssertNil(cache.lookup(windowID: windowID, windowFrame: frame))
    }

    func testStoringAgainReplacesTheEntryAndRestartsItsLifetime() {
        let clock = ManualClock()
        let cache = makeCache(clock)
        cache.store("first", windowID: windowID, windowFrame: frame)
        clock.advance(lifetime - 1)
        cache.store("second", windowID: windowID, windowFrame: frame)
        clock.advance(lifetime - 1)
        XCTAssertEqual(cache.lookup(windowID: windowID, windowFrame: frame), "second")
    }

    // MARK: - Capturing through the kept lookup

    /// Records what the capture flow asked for and answers from a script.
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var lookUpsMade = 0
        private var capturedWith: [String] = []
        private var replies: [WindowImageReply] = []
        /// What each capture answers, by the lookup it was given.
        let answers: [String: WindowImageReply]
        /// What a fresh lookup finds.
        let freshLookup: String

        init(freshLookup: String, answers: [String: WindowImageReply]) {
            self.freshLookup = freshLookup
            self.answers = answers
        }

        var lookUps: Int { lock.withLock { lookUpsMade } }
        var captures: [String] { lock.withLock { capturedWith } }
        var received: [WindowImageReply] { lock.withLock { replies } }

        func lookUp(_ found: @escaping @Sendable (String) -> Void) {
            lock.withLock { lookUpsMade += 1 }
            found(freshLookup)
        }

        func capture(_ lookup: String, _ reply: @escaping @Sendable (WindowImageReply) -> Void) {
            lock.withLock { capturedWith.append(lookup) }
            reply(answers[lookup] ?? .failed("unscripted"))
        }

        func reply(_ result: WindowImageReply) { lock.withLock { replies.append(result) } }
    }

    private func run(_ cache: ScreenCaptureKitWindowCache<String>, _ recorder: Recorder) {
        cache.capture(
            windowID: windowID, windowFrame: frame,
            lookUp: { recorder.lookUp($0) },
            isFound: { $0 != "not-found" },
            captureWith: { recorder.capture($0, $1) },
            reply: { recorder.reply($0) })
    }

    private func isImage(_ reply: WindowImageReply?) -> Bool {
        if case .image = reply { return true } else { return false }
    }

    func testFirstCaptureLooksUpAndKeepsTheLookup() {
        let cache = makeCache(ManualClock())
        let recorder = Recorder(freshLookup: "fresh", answers: ["fresh": .image(Data([1]))])
        run(cache, recorder)
        XCTAssertEqual(recorder.lookUps, 1)
        XCTAssertTrue(isImage(recorder.received.first))
        XCTAssertEqual(cache.lookup(windowID: windowID, windowFrame: frame), "fresh")
    }

    func testSecondCaptureReusesTheKeptLookupWithoutLookingUp() {
        let cache = makeCache(ManualClock())
        let recorder = Recorder(freshLookup: "fresh", answers: ["fresh": .image(Data([1]))])
        run(cache, recorder)
        run(cache, recorder)
        XCTAssertEqual(recorder.lookUps, 1)
        XCTAssertEqual(recorder.captures, ["fresh", "fresh"])
        XCTAssertEqual(recorder.received.count, 2)
    }

    func testKeptLookupThatFailsIsReplacedByAFreshOneInTheSameRequest() {
        let cache = makeCache(ManualClock())
        cache.store("stale", windowID: windowID, windowFrame: frame)
        let recorder = Recorder(freshLookup: "fresh", answers: [
            "stale": .failed("window: no image"), "fresh": .image(Data([2])),
        ])
        run(cache, recorder)
        XCTAssertEqual(recorder.captures, ["stale", "fresh"])
        XCTAssertEqual(recorder.lookUps, 1)
        XCTAssertEqual(recorder.received.count, 1, "one request answers once")
        XCTAssertTrue(isImage(recorder.received.first))
        XCTAssertEqual(cache.lookup(windowID: windowID, windowFrame: frame), "fresh")
    }

    func testFreshCaptureThatFailsKeepsNothing() {
        let cache = makeCache(ManualClock())
        let recorder = Recorder(freshLookup: "fresh", answers: ["fresh": .failed("no image")])
        run(cache, recorder)
        XCTAssertEqual(recorder.received.count, 1)
        XCTAssertFalse(isImage(recorder.received.first))
        XCTAssertNil(cache.lookup(windowID: windowID, windowFrame: frame))
    }

    func testLookupThatDidNotFindTheWindowIsNotKept() {
        let cache = makeCache(ManualClock())
        let recorder = Recorder(freshLookup: "not-found", answers: ["not-found": .windowNotShareable])
        run(cache, recorder)
        guard case .windowNotShareable = recorder.received.first else {
            return XCTFail("expected windowNotShareable, got \(String(describing: recorder.received.first))")
        }
        XCTAssertNil(cache.lookup(windowID: windowID, windowFrame: frame))
    }
}
