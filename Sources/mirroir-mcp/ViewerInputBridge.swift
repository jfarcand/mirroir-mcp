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
// ABOUTME: Runs viewer input on the phone one action at a time as MCP tool calls, coalescing motion that piles up meanwhile.
// ABOUTME: Tracks the held touch for the "host focus borrowed" badge and reports the last refusal to the hub.

import CoreGraphics
import Foundation
import HelperLib

/// The viewer's input worker. Every client's actions land in one queue, so
/// two people driving at once take turns, and each action becomes a tool call
/// on the serve loop, so a viewer action and an agent's call never overlap.
/// While a call runs, newer touch moves collapse into one (a touch refuses
/// overlapping moves), wheel clicks add up and typed text joins.
///
/// Input never runs behind an agent: what arrives while an agent's tool call
/// runs is dropped, and so is what was still queued, or waiting for the loop,
/// when an agent's call began. Releasing a held touch and handing copied text
/// to the pasteboard always run.
///
/// Session accumulator: the queue and the flags are under `lock`; calls run
/// on `worker`, one at a time.
final class ViewerInputBridge: @unchecked Sendable {

    private let caller: any ViewerToolCalling
    private let pasteboard: any PasteboardAccessing
    private var onTouchHeld: @Sendable (Bool) -> Void = { _ in }
    private var onResult: @Sendable (ViewerToolResult) -> Void = { _ in }
    private let scrollSwipeMs: Int
    private let worker = DispatchQueue(label: "mirroir.viewer.input")
    private let lock = NSLock()
    private var queue = ViewerInputQueue()
    private var draining = false
    /// Bumped as each agent tool call begins; a viewer call runs only when it
    /// has not moved since the call was taken off the queue.
    private var agentEpoch: UInt64 = 0
    private var agentCalls = 0
    // Confined to `worker`.
    private var touchHeld = false
    // Confined to `worker`: who began the held touch, nil for the owner's own viewer.
    private var touchHolder: ViewerSessionAuthority?
    // Confined to `worker`: the agent epoch the running item was taken at,
    // nil for input that always runs.
    private var currentEpoch: UInt64?

    init(caller: any ViewerToolCalling, pasteboard: any PasteboardAccessing = GeneralPasteboard(),
         scrollSwipeMs: Int = TimingConstants.viewerScrollSwipeMs) {
        self.caller = caller
        self.pasteboard = pasteboard
        self.scrollSwipeMs = scrollSwipeMs
    }

    /// Say who hears about the input, before the first `enqueue`.
    ///
    /// - Parameters:
    ///   - touchHeld: Told when a viewer touch starts and stops holding the
    ///     phone (and the Mac's front app with it).
    ///   - result: Told what each call answered.
    func observe(touchHeld: @escaping @Sendable (Bool) -> Void,
                 result: @escaping @Sendable (ViewerToolResult) -> Void) {
        lock.withLock {
            onTouchHeld = touchHeld
            onResult = result
        }
    }

    /// Queue `actions`, computed on a frame of `frameWindowSize` points, for the client connected
    /// under `authority`: each runs under what the owner lets that client do. Nil is the owner.
    func enqueue(_ actions: [ViewerInputAction], frameWindowSize: CGSize?, authority: ViewerSessionAuthority? = nil) {
        guard !actions.isEmpty else { return }
        let (start, dropped): (Bool, Bool) = lock.withLock {
            let admitted = agentCalls > 0 ? actions.filter(Self.alwaysRuns) : actions
            for action in admitted { queue.append(action, frameWindowSize: frameWindowSize, authority: authority) }
            let dropped = admitted.count < actions.count
            guard !admitted.isEmpty, !draining else { return (false, dropped) }
            draining = true
            return (true, dropped)
        }
        if dropped { report(.overtakenByAgent) }
        if start { worker.async { [self] in drain() } }
    }

    /// An agent's tool call is about to run: drop the queued input it overtakes.
    func agentCallStarted() {
        let dropped: Bool = lock.withLock {
            agentEpoch &+= 1
            agentCalls += 1
            return queue.removeAll { !Self.alwaysRuns($0) } > 0
        }
        if dropped { report(.overtakenByAgent) }
    }

    /// An agent's tool call finished.
    func agentCallEnded() {
        lock.withLock { agentCalls -= 1 }
    }

    /// The tool whose permission text pasted into the viewer needs: through
    /// Universal Clipboard it reaches the phone as typed text would.
    static let pasteTool = "type_text"

    /// The tool whose permission pressing Resume needs: it presses a button for the client.
    static let resumeTool = "tap"

    /// Input that runs even behind an agent: it lifts a held touch or only
    /// touches the Mac's pasteboard.
    private static func alwaysRuns(_ action: ViewerInputAction) -> Bool {
        switch action {
        case .touchEnd, .touchCancel, .pasteboard: return true
        default: return false
        }
    }

    /// Wait until every queued action has run; for tests and shutdown.
    func waitUntilIdle() {
        worker.sync {}
        while lock.withLock({ draining }) { worker.sync {} }
    }

    private func drain() {
        while let (item, epoch) = lock.withLock({ () -> (ViewerInputQueue.Item, UInt64)? in
            guard let next = queue.popFirst() else {
                draining = false
                return nil
            }
            return (next, agentEpoch)
        }) {
            CallerScope.$rules.withValue(item.authority?.rules) { run(item, epoch: epoch) }
        }
    }

    private func run(_ item: ViewerInputQueue.Item, epoch: UInt64) {
        let size = item.frameWindowSize
        currentEpoch = Self.alwaysRuns(item.action) ? nil : epoch
        defer { currentEpoch = nil }
        switch item.action {
        case .tap(let point):
            report(call("tap", ["x": number(point.x), "y": number(point.y)], size))
        case .longPress(let point, let durationMs):
            report(call("long_press", ["x": number(point.x), "y": number(point.y),
                                       "duration_ms": .number(Double(durationMs))], size))
        case .touchBegin(let point):
            guard !touchHeld || touchHolder == item.authority else {
                return report(ViewerToolResult(text: "Another viewer is holding a touch.", isError: true))
            }
            let result = call("touch", ["action": .string("begin"), "x": number(point.x), "y": number(point.y)], size)
            touchHolder = item.authority
            setTouchHeld(!result.isError)
            report(result)
        case .touchMove(let point, let durationMs):
            guard touchHeld, touchHolder == item.authority else { return }
            let result = call("touch", ["action": .string("move"), "x": number(point.x), "y": number(point.y),
                                        "duration_ms": .number(Double(durationMs))], size)
            // A move refused because the window changed size released the touch.
            if result.isError { release(action: "cancel") }
            report(result)
        case .touchEnd:
            guard touchHeld, touchHolder == item.authority else { return }
            release(action: "end")
        case .touchCancel:
            guard touchHeld, touchHolder == item.authority else { return }
            release(action: "cancel")
        case .swipe(let from, let to, let durationMs):
            report(swipe(from: from, to: to, durationMs: durationMs, size: size))
        case .scroll(let at, let dx, let dy):
            let to = clamped(CGPoint(x: at.x + dx, y: at.y + dy), in: size)
            report(swipe(from: at, to: to, durationMs: scrollSwipeMs, size: size))
        case .type(let text):
            report(call("type_text", ["text": .string(text)], nil))
        case .pressKey(let key, let modifiers):
            report(call("press_key", ["key": .string(key), "modifiers": .array(modifiers.map { .string($0) })], nil))
        // iPhone Mirroring's own shortcuts, sent as keys: the keyboard path
        // reaches the window without taking the Mac's front, where the
        // press_home family goes through the app's menu, which needs it.
        case .home:
            report(pressShortcut(MirroringShortcutKeys.home))
        case .appSwitcher:
            report(pressShortcut(MirroringShortcutKeys.appSwitcher))
        case .spotlight:
            report(pressShortcut(MirroringShortcutKeys.spotlight))
        case .resume:
            guard caller.permits(Self.resumeTool) else {
                return report(ViewerToolResult(text: "Resume was not pressed: this viewer may only watch.", isError: true))
            }
            report(caller.resume(admit: admission()))
        case .pasteboard(let text):
            guard caller.permits(Self.pasteTool) else {
                report(ViewerToolResult(
                    text: "The viewer's copied text was not passed on: \(Self.pasteTool) is not allowed now "
                        + "(permissions.json, or the owner's pause).",
                    isError: true))
                return
            }
            if !pasteboard.replaceContents(with: text) {
                report(ViewerToolResult(text: "The Mac's pasteboard refused the viewer's copied text.", isError: true))
            }
        }
    }

    private func pressShortcut(_ key: String) -> ViewerToolResult {
        call("press_key", ["key": .string(key), "modifiers": .array([.string(MirroringShortcutKeys.modifier)])], nil)
    }

    private func release(action: String) {
        // A held touch is lifted whatever the client may do by now: refused, it would stay down.
        let result = CallerScope.$rules.withValue(nil) { call("touch", ["action": .string(action)], nil) }
        setTouchHeld(false)
        report(result)
    }

    private func swipe(from: CGPoint, to: CGPoint, durationMs: Int, size: CGSize?) -> ViewerToolResult {
        call("swipe", ["from_x": number(from.x), "from_y": number(from.y),
                       "to_x": number(to.x), "to_y": number(to.y),
                       "duration_ms": .number(Double(durationMs))], size)
    }

    /// Whether the running action may still run: not when an agent's call
    /// began after it was taken from the queue.
    private func admission() -> @Sendable () -> Bool {
        guard let epoch = currentEpoch else { return { true } }
        return { [self] in lock.withLock { agentEpoch } == epoch }
    }

    private func call(_ tool: String, _ arguments: [String: JSONValue], _ size: CGSize?) -> ViewerToolResult {
        let result = caller.call(tool: tool, arguments: arguments, frameWindowSize: size, admit: admission())
        if result.isError { DebugLog.log("viewer", "\(tool) refused: \(result.text)") }
        return result
    }

    private func report(_ result: ViewerToolResult) {
        let handler = lock.withLock { onResult }
        handler(result)
    }

    private func setTouchHeld(_ held: Bool) {
        guard held != touchHeld else { return }
        touchHeld = held
        let handler = lock.withLock { onTouchHeld }
        handler(held)
    }

    private func number(_ value: CGFloat) -> JSONValue {
        .number(Double(value))
    }

    /// `point` kept one point inside a window of `size`, so a scroll near an
    /// edge still lands on the phone.
    private func clamped(_ point: CGPoint, in size: CGSize?) -> CGPoint {
        guard let size, size.width > 2, size.height > 2 else { return point }
        return CGPoint(x: min(max(point.x, 1), size.width - 1), y: min(max(point.y, 1), size.height - 1))
    }
}

/// `ViewerToolCalling` on the serve loop: each call is a `tools/call`
/// through `MCPServer.handleRequest`, run on the loop's thread in turn with
/// every agent call, inside a `ViewerCallScope` naming the viewer's frame.
///
/// While the mirror is paused no input tool is called: their preamble could
/// restart iPhone Mirroring, which takes the Mac's front. Resume is pressed
/// instead, through Accessibility, when the viewer asks for it (`resume`) or
/// taps the paused overlay; the tap itself is never sent.
final class ViewerLoopToolCaller: ViewerToolCalling, @unchecked Sendable {
    /// How often a resume checks whether the session is back.
    static let resumePollUs: useconds_t = 100_000

    private let server: MCPServer
    private let loop: SerialJobLoop
    private let bridge: any WindowBridging
    private let lock = NSLock()
    private var nextID = 0

    init(server: MCPServer, loop: SerialJobLoop, bridge: any WindowBridging) {
        self.server = server
        self.loop = loop
        self.bridge = bridge
    }

    func call(tool: String, arguments: [String: JSONValue], frameWindowSize: CGSize?,
              admit: @escaping @Sendable () -> Bool) -> ViewerToolResult {
        let id: Int = lock.withLock {
            nextID += 1
            return nextID
        }
        // Named, so the call goes to the window the viewer shows even while
        // switch_target has made another Mac's serve the agent's target.
        var named = arguments
        named["target"] = .string(bridge.targetName)
        let request = JSONRPCRequest(
            id: .string("viewer-\(id)"), method: "tools/call",
            params: .object(["name": .string(tool), "arguments": .object(named)]))
        let scope = ViewerCallScope.Call(frameWindowSize: frameWindowSize)
        // The loop's thread does not inherit what is bound on this one.
        let rules = CallerScope.rules
        let server = self.server
        let bridge = self.bridge
        // Judged on the loop's thread, just before the call: nothing else runs in between.
        let outcome = loop.perform { () -> LoopOutcome? in
            guard admit() else { return .overtaken }
            guard bridge.getState() != .paused else {
                // A tap on the paused overlay means Resume; any other input waits for it.
                return tool == ViewerInputBridge.resumeTool && server.permits(tool, rules: rules)
                    ? .resumed(Self.resume(bridge)) : .paused
            }
            return .answered(ViewerCallScope.$current.withValue(scope) { 
                server.handleRequest(request, call: MCPCallControl(callerRules: rules))
            })
        }
        switch outcome {
        case .overtaken?: return .overtakenByAgent
        case .paused?: return .pausedByMirroring
        case .resumed(let result)?: return result
        case .answered(let response)?: return Self.result(of: response)
        case nil: return Self.result(of: nil)
        }
    }

    func permits(_ tool: String) -> Bool {
        server.permits(tool)
    }

    func resume(admit: @escaping @Sendable () -> Bool) -> ViewerToolResult {
        let bridge = self.bridge
        let outcome = loop.perform { () -> ViewerToolResult? in
            guard admit() else { return .overtakenByAgent }
            return Self.resume(bridge)
        }
        return outcome ?? Self.result(of: nil)
    }

    /// Press Resume on a plain "Connection Paused" and wait for the session to
    /// come back. Other interruptions (the Mac locked, the iPhone in use) need
    /// the person at the phone or the Mac, and are only described.
    static func resume(_ viewerBridge: any WindowBridging) -> ViewerToolResult {
        let bridge = (viewerBridge as? ActiveTargetWindowBridge)?.current ?? viewerBridge
        guard bridge.getState() == .paused else {
            return ViewerToolResult(text: "iPhone Mirroring is not paused.", isError: false)
        }
        guard let mirroring = bridge as? MenuActionCapable,
              let block = mirroring.sessionBlock(), block.move == .pressResume else {
            let block = (bridge as? MenuActionCapable)?.sessionBlock()
            return ViewerToolResult(
                text: "iPhone Mirroring is paused, and Resume does not clear it"
                    + (block.map { ": the window says \($0.said). \($0.move.advice)" } ?? "."),
                isError: true)
        }
        guard ResumeOverlayEscape.resume(mirroring, tag: "viewer") else {
            return ViewerToolResult(text: "iPhone Mirroring's Resume button could not be pressed.", isError: true)
        }
        // The overlay can give way to another screen, such as iPhone Mirroring
        // asking for the Mac's password, so only a connected session counts.
        let deadline = DispatchTime.now() + .microseconds(Int(EnvConfig.resumeFromPausedUs))
        while bridge.getState() != .connected, DispatchTime.now() < deadline { usleep(resumePollUs) }
        guard bridge.getState() == .connected else {
            let next = mirroring.sessionBlock()
            return ViewerToolResult(
                text: "Resume was pressed, and iPhone Mirroring is not connected"
                    + (next.map { ": the window says \($0.said). \($0.move.advice)" } ?? "."),
                isError: true)
        }
        DebugLog.persist("viewer", "resumed iPhone Mirroring from the viewer")
        return ViewerToolResult(text: "Resumed.", isError: false)
    }

    /// What one turn on the loop came back with.
    private enum LoopOutcome: Sendable {
        case overtaken
        case paused
        case resumed(ViewerToolResult)
        case answered(JSONRPCResponse?)
    }

    /// The text and error flag of a `tools/call` response.
    static func result(of response: JSONRPCResponse?) -> ViewerToolResult {
        guard let response else { return ViewerToolResult(text: "No answer from the server.", isError: true) }
        if let error = response.error { return ViewerToolResult(text: error.message, isError: true) }
        let isError = response.result?.member("isError")?.asBool() ?? false
        var lines: [String] = []
        if case .array(let content)? = response.result?.member("content") {
            lines = content.compactMap { $0.member("text")?.asString() }
        }
        return ViewerToolResult(text: lines.joined(separator: "\n"), isError: isError)
    }
}
