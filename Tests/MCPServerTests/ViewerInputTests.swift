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
// ABOUTME: Tests for viewer input: pointer gestures in both drag modes, motion coalescing, and the tool calls they become.
// ABOUTME: Ends with real tools/call through MCPServer on a SerialJobLoop, where a stale viewer frame is refused.

import CoreGraphics
import XCTest
import HelperLib
@testable import mirroir_mcp

final class ViewerInputTests: XCTestCase {

    private let thresholds = ViewerPointerTracker.Thresholds(
        slopPoints: 8, longPressMs: 500, touchMoveMaxMs: 100, scrollStepPoints: 40, dragSwipeMaxMs: 1000,
        longPressMaxMs: 5000)

    // MARK: - Gestures

    func testAPressWithoutMovementIsATap() {
        var tracker = ViewerPointerTracker(mode: .handback, thresholds: thresholds)
        XCTAssertEqual(tracker.handle(mask: 1, point: CGPoint(x: 10, y: 10), time: 0), [])
        XCTAssertEqual(tracker.handle(mask: 1, point: CGPoint(x: 13, y: 12), time: 0.05), [], "inside the slop")
        XCTAssertEqual(tracker.handle(mask: 0, point: CGPoint(x: 13, y: 12), time: 0.1), [.tap(CGPoint(x: 10, y: 10))])
    }

    func testAHeldPressIsALongPress() {
        var tracker = ViewerPointerTracker(mode: .scroll, thresholds: thresholds)
        _ = tracker.handle(mask: 1, point: CGPoint(x: 5, y: 5), time: 1)
        XCTAssertEqual(tracker.handle(mask: 0, point: CGPoint(x: 5, y: 5), time: 1.8),
                       [.longPress(CGPoint(x: 5, y: 5), durationMs: 800)])
    }

    func testAHandbackDragHoldsATouchFromItsStart() {
        var tracker = ViewerPointerTracker(mode: .handback, thresholds: thresholds)
        _ = tracker.handle(mask: 1, point: CGPoint(x: 10, y: 10), time: 0)
        XCTAssertEqual(tracker.handle(mask: 1, point: CGPoint(x: 10, y: 30), time: 0.05),
                       [.touchBegin(CGPoint(x: 10, y: 10)), .touchMove(CGPoint(x: 10, y: 30), durationMs: 50)])
        XCTAssertTrue(tracker.holdsTouch)
        XCTAssertEqual(tracker.handle(mask: 1, point: CGPoint(x: 10, y: 60), time: 1.0),
                       [.touchMove(CGPoint(x: 10, y: 60), durationMs: 100)], "a move lasts at most the cap")
        XCTAssertEqual(tracker.handle(mask: 0, point: CGPoint(x: 10, y: 60), time: 1.1), [.touchEnd])
        XCTAssertFalse(tracker.holdsTouch)
    }

    func testAScrollModeDragIsOneSwipeOnRelease() {
        var tracker = ViewerPointerTracker(mode: .scroll, thresholds: thresholds)
        _ = tracker.handle(mask: 1, point: CGPoint(x: 100, y: 400), time: 0)
        XCTAssertEqual(tracker.handle(mask: 1, point: CGPoint(x: 100, y: 300), time: 0.1), [])
        XCTAssertEqual(tracker.handle(mask: 0, point: CGPoint(x: 100, y: 200), time: 0.3),
                       [.swipe(from: CGPoint(x: 100, y: 400), to: CGPoint(x: 100, y: 200), durationMs: 300)])
        XCTAssertFalse(tracker.holdsTouch, "scroll mode never holds the Mac's pointer")
    }

    func testWheelClicksScrollAndResetReleasesAHeldTouch() {
        var tracker = ViewerPointerTracker(mode: .handback, thresholds: thresholds)
        let at = CGPoint(x: 50, y: 50)
        XCTAssertEqual(tracker.handle(mask: ViewerPointerTracker.wheelDown, point: at, time: 0),
                       [.scroll(at: at, dx: 0, dy: -40)])
        XCTAssertEqual(tracker.handle(mask: 0, point: at, time: 0.01), [], "the release of a wheel click is nothing")
        XCTAssertEqual(tracker.handle(mask: ViewerPointerTracker.wheelUp, point: at, time: 0.02),
                       [.scroll(at: at, dx: 0, dy: 40)])
        _ = tracker.handle(mask: 1, point: at, time: 1)
        _ = tracker.handle(mask: 1, point: CGPoint(x: 50, y: 90), time: 1.1)
        XCTAssertEqual(tracker.reset(), [.touchCancel])
        XCTAssertEqual(tracker.reset(), [])
    }

    func testTheQueueCoalescesMovesScrollsAndText() {
        var queue = ViewerInputQueue(maxMoveMs: 100)
        let size = CGSize(width: 300, height: 600)
        queue.append(.touchBegin(CGPoint(x: 1, y: 1)), frameWindowSize: size)
        queue.append(.touchMove(CGPoint(x: 1, y: 5), durationMs: 40), frameWindowSize: size)
        queue.append(.touchMove(CGPoint(x: 1, y: 9), durationMs: 80), frameWindowSize: size)
        queue.append(.touchEnd, frameWindowSize: nil)
        queue.append(.scroll(at: CGPoint(x: 2, y: 2), dx: 0, dy: 40), frameWindowSize: size)
        queue.append(.scroll(at: CGPoint(x: 3, y: 3), dx: 0, dy: 40), frameWindowSize: size)
        queue.append(.type("h"), frameWindowSize: nil)
        queue.append(.type("i"), frameWindowSize: nil)
        XCTAssertEqual(queue.items.map(\.action), [
            .touchBegin(CGPoint(x: 1, y: 1)), .touchMove(CGPoint(x: 1, y: 9), durationMs: 100), .touchEnd,
            .scroll(at: CGPoint(x: 2, y: 2), dx: 0, dy: 80), .type("hi"),
        ])
    }

    // MARK: - Bridge

    func testActionsBecomeToolCallsAndTheTouchBadgeFollowsTheHold() {
        let caller = RecordingToolCaller()
        let bridge = ViewerInputBridge(caller: caller, pasteboard: MemoryPasteboard(), scrollSwipeMs: 150)
        let held = LockedFlags()
        bridge.observe(touchHeld: { held.append($0) }, result: { _ in })
        let size = CGSize(width: 300, height: 600)
        bridge.enqueue([.touchBegin(CGPoint(x: 10, y: 10)), .touchMove(CGPoint(x: 10, y: 50), durationMs: 30),
                        .touchEnd, .scroll(at: CGPoint(x: 150, y: 590), dx: 0, dy: 40), .pressKey(key: "a", modifiers: ["command"])],
                       frameWindowSize: size)
        bridge.waitUntilIdle()
        XCTAssertEqual(caller.calls.map(\.tool), ["touch", "touch", "touch", "swipe", "press_key"])
        XCTAssertEqual(caller.calls[0].arguments["action"], .string("begin"))
        XCTAssertEqual(caller.calls[1].arguments["duration_ms"], .number(30))
        XCTAssertEqual(caller.calls[2].arguments["action"], .string("end"))
        XCTAssertEqual(caller.calls[3].arguments["to_y"], .number(599), "a scroll stays inside the window")
        XCTAssertEqual(caller.calls[3].frameWindowSize, size)
        XCTAssertNil(caller.calls[4].frameWindowSize, "keys carry no coordinates")
        XCTAssertEqual(held.values, [true, false])
    }

    func testEachClientsInputRunsUnderItsOwnRulesAndNeverJoinsAnothers() {
        let caller = RecordingToolCaller()
        let bridge = ViewerInputBridge(caller: caller, pasteboard: MemoryPasteboard())
        let limited = ViewerSessionAuthority(grantID: "g1", bearer: "t1", rules: { .chosen })
        bridge.enqueue([.type("a")], frameWindowSize: nil, authority: limited)
        bridge.enqueue([.type("b")], frameWindowSize: nil)
        bridge.enqueue([.touchBegin(.zero), .touchEnd], frameWindowSize: nil, authority: limited)
        bridge.waitUntilIdle()
        XCTAssertEqual(caller.rules, [.chosen, nil, .chosen, nil], "lifting a finger is never refused")
        var queue = ViewerInputQueue()
        queue.append(.type("a"), frameWindowSize: nil, authority: limited)
        queue.append(.type("b"), frameWindowSize: nil)
        XCTAssertEqual(queue.items.count, 2)
    }

    func testOneViewerNeitherMovesNorEndsAnothersTouch() {
        let caller = RecordingToolCaller()
        let bridge = ViewerInputBridge(caller: caller, pasteboard: MemoryPasteboard())
        let held = LockedFlags()
        bridge.observe(touchHeld: { held.append($0) }, result: { _ in })
        let other = ViewerSessionAuthority(grantID: "g1", bearer: "t1", rules: { .lookOnly })
        let size = CGSize(width: 100, height: 100)
        bridge.enqueue([.touchBegin(.zero)], frameWindowSize: size)
        bridge.enqueue([.touchBegin(.zero), .touchMove(CGPoint(x: 0, y: 40), durationMs: 10), .touchEnd, .touchCancel],
                       frameWindowSize: size, authority: other)
        bridge.enqueue([.touchEnd], frameWindowSize: size)
        bridge.waitUntilIdle()
        XCTAssertEqual(caller.calls.map { $0.arguments["action"] }, [.string("begin"), .string("end")])
        XCTAssertEqual(held.values, [true, false])
    }

    func testMovesAfterARefusedBeginAreNotSent() {
        let caller = RecordingToolCaller()
        caller.refusals["touch"] = "touch is not allowed"
        let bridge = ViewerInputBridge(caller: caller, pasteboard: MemoryPasteboard())
        let refusals = LockedStrings()
        bridge.observe(touchHeld: { _ in }, result: { if $0.isError { refusals.append($0.text) } })
        bridge.enqueue([.touchBegin(.zero), .touchMove(CGPoint(x: 0, y: 40), durationMs: 10), .touchEnd],
                       frameWindowSize: CGSize(width: 100, height: 100))
        bridge.waitUntilIdle()
        XCTAssertEqual(caller.calls.count, 1)
        XCTAssertEqual(refusals.values, ["touch is not allowed"])
    }

    func testInputArrivingWhileAnAgentDrivesIsDroppedButThePasteboardStillTakesText() {
        let caller = RecordingToolCaller()
        let pasteboard = MemoryPasteboard()
        let bridge = ViewerInputBridge(caller: caller, pasteboard: pasteboard)
        let refusals = LockedStrings()
        bridge.observe(touchHeld: { _ in }, result: { if $0.isError { refusals.append($0.text) } })
        let size = CGSize(width: 300, height: 600)
        bridge.agentCallStarted()
        bridge.enqueue([.tap(CGPoint(x: 10, y: 10)), .pasteboard("copied")], frameWindowSize: size)
        bridge.waitUntilIdle()
        XCTAssertTrue(caller.calls.isEmpty, "nothing reached the phone behind the agent")
        XCTAssertEqual(pasteboard.string(), "copied")
        XCTAssertEqual(refusals.values, [ViewerToolResult.overtakenByAgent.text])

        bridge.agentCallEnded()
        bridge.enqueue([.tap(CGPoint(x: 10, y: 10))], frameWindowSize: size)
        bridge.waitUntilIdle()
        XCTAssertEqual(caller.calls.map(\.tool), ["tap"], "input runs again once the agent is done")
    }

    func testPastedTextNeedsTypeTextPermission() {
        let caller = RecordingToolCaller()
        caller.forbidden = [ViewerInputBridge.pasteTool]
        let pasteboard = MemoryPasteboard()
        let bridge = ViewerInputBridge(caller: caller, pasteboard: pasteboard)
        let refusals = LockedStrings()
        bridge.observe(touchHeld: { _ in }, result: { if $0.isError { refusals.append($0.text) } })
        bridge.enqueue([.pasteboard("secret")], frameWindowSize: nil)
        bridge.waitUntilIdle()
        XCTAssertNil(pasteboard.string(), "nothing reaches the pasteboard")
        XCTAssertEqual(refusals.values.count, 1)
        XCTAssertTrue(refusals.values.first?.contains("type_text is not allowed now") == true)
    }

    func testInputQueuedOrWaitingWhenAnAgentCallBeginsIsNotRun() {
        let caller = GatedToolCaller()
        let bridge = ViewerInputBridge(caller: caller, pasteboard: MemoryPasteboard())
        let refusals = LockedStrings()
        bridge.observe(touchHeld: { _ in }, result: { if $0.isError { refusals.append($0.text) } })
        let size = CGSize(width: 300, height: 600)
        bridge.enqueue([.tap(CGPoint(x: 10, y: 10))], frameWindowSize: size)
        XCTAssertEqual(caller.entered.wait(timeout: .now() + 5), .success, "the first tap is waiting for its turn")
        bridge.enqueue([.tap(CGPoint(x: 20, y: 20))], frameWindowSize: size)
        bridge.agentCallStarted()
        caller.gate.signal()
        bridge.waitUntilIdle()
        bridge.agentCallEnded()
        XCTAssertEqual(caller.admitted, [false], "the waiting tap was refused its turn, the queued one never asked")
        XCTAssertEqual(refusals.values, Array(repeating: ViewerToolResult.overtakenByAgent.text, count: 2))
    }

    // MARK: - Through the server

    /// A server with the real tools over stub input, served on a loop thread.
    private func loopServer(windowSize: CGSize, state: WindowState = .connected,
                            bridge: StubBridge = StubBridge())
        -> (ViewerLoopToolCaller, StubInput, SerialJobLoop) {
        let policy = PermissionPolicy(skipPermissions: true, config: nil)
        let server = MCPServer(policy: policy, transport: .http)
        bridge.windowInfo = WindowInfo(windowID: 1, position: .zero, size: windowSize, pid: 1)
        bridge.state = state
        let input = StubInput()
        let describer = StubDescriber()
        describer.describeResult = ScreenDescriber.DescribeResult(
            elements: [TapPoint(text: "General", tapX: 100, tapY: 200, confidence: 0.9)], screenshotBase64: "")
        MirroirMCP.registerTools(
            server: server, registry: makeTestRegistry(bridge: bridge, input: input, describer: describer),
            policy: policy)
        let loop = SerialJobLoop()
        let thread = Thread { loop.runUntilClosed() }
        thread.start()
        return (ViewerLoopToolCaller(server: server, loop: loop, bridge: bridge), input, loop)
    }

    func testAViewerTapRunsAsAToolCallWithoutReadingTheScreen() {
        let (caller, input, loop) = loopServer(windowSize: CGSize(width: 410, height: 898))
        defer { loop.close() }
        let result = caller.call(tool: "tap", arguments: ["x": .number(100), "y": .number(200)],
                                 frameWindowSize: CGSize(width: 410, height: 898))
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(input.tapCalls.map(\.x), [100])
        XCTAssertEqual(input.tapCalls.map(\.y), [200])
        XCTAssertFalse(result.text.contains("Screen now:"), "a viewer click reads nothing back: \(result.text)")
    }

    /// A paused bridge showing "Connection Paused", connected again once Resume is pressed.
    private func connectionPaused() -> StubBridge {
        let bridge = StubBridge()
        bridge.block = SessionBlock(quoted: ["Connection Paused", "[Resume]"], move: .pressResume)
        bridge.connectOnResume = true
        return bridge
    }

    func testNoInputIsSentWhileTheMirrorIsPaused() {
        let bridge = connectionPaused()
        let (caller, input, loop) = loopServer(windowSize: CGSize(width: 410, height: 898), state: .paused,
                                               bridge: bridge)
        defer { loop.close() }
        for tool in ["press_key", "swipe"] {
            let result = caller.call(tool: tool, arguments: ["key": .string("a")], frameWindowSize: nil)
            XCTAssertEqual(result, .pausedByMirroring)
        }
        XCTAssertTrue(input.keyboardLog.isEmpty)
        XCTAssertTrue(input.swipeCalls.isEmpty)
        XCTAssertEqual(bridge.pressResumeCount, 0, "only Resume or a tap on the overlay resumes")
    }

    func testResumePressesResumeWhilePaused() {
        let bridge = connectionPaused()
        let (caller, input, loop) = loopServer(windowSize: CGSize(width: 410, height: 898), state: .paused,
                                               bridge: bridge)
        defer { loop.close() }
        let result = caller.resume(admit: { true })
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(bridge.pressResumeCount, 1)
        XCTAssertEqual(bridge.state, .connected)
        XCTAssertTrue(input.tapCalls.isEmpty, "nothing is tapped on the phone")
    }

    func testATapOnThePausedOverlayResumesAndIsNotSent() {
        let bridge = connectionPaused()
        let (caller, input, loop) = loopServer(windowSize: CGSize(width: 410, height: 898), state: .paused,
                                               bridge: bridge)
        defer { loop.close() }
        let result = caller.call(tool: "tap", arguments: ["x": .number(157), "y": .number(446)],
                                 frameWindowSize: CGSize(width: 410, height: 898))
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(bridge.pressResumeCount, 1)
        XCTAssertTrue(input.tapCalls.isEmpty, "the tap was read on the paused screen, so it is not sent")
    }

    /// serve hands the viewer the active target through `ActiveTargetWindowBridge`,
    /// which forwards only `WindowBridging`: Resume must still reach the target's own bridge.
    func testResumeReachesTheTargetThroughTheViewersBridge() {
        let bridge = connectionPaused()
        bridge.state = .paused
        let registry = makeTestRegistry(bridge: bridge, input: StubInput(), describer: StubDescriber())
        let result = ViewerLoopToolCaller.resume(ActiveTargetWindowBridge(registry: registry))
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(bridge.pressResumeCount, 1)
    }

    /// douche, 2026-12-01: Resume was pressed and iPhone Mirroring then asked
    /// for the Mac's password. That is not a resumed session.
    func testResumeThatEndsOnAnotherScreenIsNotReportedAsResumed() {
        let bridge = connectionPaused()
        bridge.connectOnResume = false
        let (caller, _, loop) = loopServer(windowSize: CGSize(width: 410, height: 898), state: .paused,
                                           bridge: bridge)
        defer { loop.close() }
        let result = caller.resume(admit: { true })
        XCTAssertTrue(result.isError, result.text)
        XCTAssertEqual(bridge.pressResumeCount, 1)
    }

    func testResumeLeavesAPauseItCannotClearToThePerson() {
        let bridge = StubBridge()
        bridge.block = SessionBlock(quoted: ["Mac is locked"], move: .unlockMac)
        let (caller, _, loop) = loopServer(windowSize: CGSize(width: 410, height: 898), state: .paused,
                                           bridge: bridge)
        defer { loop.close() }
        let result = caller.resume(admit: { true })
        XCTAssertTrue(result.isError)
        XCTAssertEqual(bridge.pressResumeCount, 0)
    }

    func testResumeIsDroppedWhenAnAgentOvertookIt() {
        let bridge = connectionPaused()
        let (caller, _, loop) = loopServer(windowSize: CGSize(width: 410, height: 898), state: .paused,
                                           bridge: bridge)
        defer { loop.close() }
        XCTAssertEqual(caller.resume(admit: { false }), .overtakenByAgent)
        XCTAssertEqual(bridge.pressResumeCount, 0)
    }

    func testACallAnAgentOvertookIsNotRun() {
        let (caller, input, loop) = loopServer(windowSize: CGSize(width: 410, height: 898))
        defer { loop.close() }
        let result = caller.call(tool: "tap", arguments: ["x": .number(100), "y": .number(200)],
                                 frameWindowSize: CGSize(width: 410, height: 898), admit: { false })
        XCTAssertEqual(result, .overtakenByAgent)
        XCTAssertTrue(input.tapCalls.isEmpty, "nothing was sent")
    }

    func testViewerCallsNameTheLocalTargetTheyShow() {
        let (caller, input, loop) = loopServer(windowSize: CGSize(width: 410, height: 898))
        defer { loop.close() }
        let result = caller.call(tool: "type_text", arguments: ["text": .string("hi")], frameWindowSize: nil)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(input.typeCalls, ["hi"], "the call reached the local target named iphone")
    }

    func testATapComputedOnAFrameOfAnotherSizeIsRefused() {
        let (caller, input, loop) = loopServer(windowSize: CGSize(width: 898, height: 410))
        defer { loop.close() }
        let result = caller.call(tool: "tap", arguments: ["x": .number(100), "y": .number(200)],
                                 frameWindowSize: CGSize(width: 410, height: 898))
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.text.contains("viewer's frame"), result.text)
        XCTAssertTrue(input.tapCalls.isEmpty, "nothing was sent")
    }
}

/// A tool caller whose first call waits at `gate` (signalling `entered`
/// first), standing in for a viewer call waiting behind an agent's turn on
/// the serve loop. Records what each call's `admit` answered.
final class GatedToolCaller: ViewerToolCalling, @unchecked Sendable {
    func permits(_ tool: String) -> Bool { true }

    let entered = DispatchSemaphore(value: 0)
    let gate = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var answers: [Bool] = []
    private var first = true

    func call(tool: String, arguments: [String: JSONValue], frameWindowSize: CGSize?,
              admit: @escaping @Sendable () -> Bool) -> ViewerToolResult {
        let waits: Bool = lock.withLock {
            defer { first = false }
            return first
        }
        if waits {
            entered.signal()
            gate.wait()
        }
        let admitted = admit()
        lock.withLock { answers.append(admitted) }
        return admitted ? ViewerToolResult(text: "ok", isError: false) : .overtakenByAgent
    }

    func resume(admit: @escaping @Sendable () -> Bool) -> ViewerToolResult {
        call(tool: "resume", arguments: [:], frameWindowSize: nil, admit: admit)
    }

    var admitted: [Bool] { lock.withLock { answers } }
}

/// Booleans appended from another thread.
final class LockedFlags: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [Bool] = []
    func append(_ value: Bool) { lock.withLock { list.append(value) } }
    var values: [Bool] { lock.withLock { list } }
}

/// Strings appended from another thread.
final class LockedStrings: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func append(_ value: String) { lock.withLock { list.append(value) } }
    var values: [String] { lock.withLock { list } }
}
