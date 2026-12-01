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
// ABOUTME: Test-only InputProviding decorator that records taps, swipes, touches and typed text while forwarding every call.
// ABOUTME: Lets FakeMirroring end-to-end tests assert on the physical tap sequence.

import XCTest
import HelperLib
@testable import mirroir_mcp

/// Test-only decorator over the real `InputSimulation`: records every tap
/// coordinate while forwarding all calls unchanged (not a mock — every gesture
/// still reaches FakeMirroring). No production type exposes the physical tap
/// sequence, which the tab-return tests must assert on.
final class TapRecordingInput: InputProviding, @unchecked Sendable {
    private let base: any InputProviding
    private let lock = NSLock()
    private var tapLog: [CGPoint] = []
    private var swipeLog: [(from: CGPoint, to: CGPoint)] = []
    private var touchLog: [TouchCommand] = []
    private var typeLog: [String] = []

    init(wrapping base: any InputProviding) {
        self.base = base
    }

    /// Ordered tap coordinates observed so far.
    var recordedTaps: [CGPoint] {
        lock.lock()
        defer { lock.unlock() }
        return tapLog
    }

    func tap(x: Double, y: Double, cursorMode: CursorMode?) -> String? {
        lock.lock()
        tapLog.append(CGPoint(x: x, y: y))
        lock.unlock()
        return base.tap(x: x, y: y, cursorMode: cursorMode)
    }

    /// Ordered swipes observed so far, as window points.
    var recordedSwipes: [(from: CGPoint, to: CGPoint)] { lock.withLock { swipeLog } }

    /// Ordered touch commands observed so far.
    var recordedTouches: [TouchCommand] { lock.withLock { touchLog } }

    /// Text typed so far, one entry per call.
    var recordedTypes: [String] { lock.withLock { typeLog } }

    func swipe(fromX: Double, fromY: Double, toX: Double, toY: Double,
               durationMs: Int, cursorMode: CursorMode?) -> String? {
        lock.withLock { swipeLog.append((CGPoint(x: fromX, y: fromY), CGPoint(x: toX, y: toY))) }
        return base.swipe(fromX: fromX, fromY: fromY, toX: toX, toY: toY,
                   durationMs: durationMs, cursorMode: cursorMode)
    }

    func drag(fromX: Double, fromY: Double, toX: Double, toY: Double,
              durationMs: Int, cursorMode: CursorMode?) -> String? {
        base.drag(fromX: fromX, fromY: fromY, toX: toX, toY: toY,
                  durationMs: durationMs, cursorMode: cursorMode)
    }

    func longPress(x: Double, y: Double, durationMs: Int, cursorMode: CursorMode?) -> String? {
        base.longPress(x: x, y: y, durationMs: durationMs, cursorMode: cursorMode)
    }

    func doubleTap(x: Double, y: Double, cursorMode: CursorMode?) -> String? {
        base.doubleTap(x: x, y: y, cursorMode: cursorMode)
    }

    func shake() -> TypeResult { base.shake() }
    func typeText(_ text: String) -> TypeResult {
        lock.withLock { typeLog.append(text) }
        return base.typeText(text)
    }
    func rememberKeyboardLayout(_ name: String) -> String? { base.rememberKeyboardLayout(name) }
    func pressKey(keyName: String, modifiers: [String]) -> TypeResult {
        base.pressKey(keyName: keyName, modifiers: modifiers)
    }
    func launchApp(name: String) -> String? { base.launchApp(name: name) }
    func ensureConnected(tag: String) -> String? { base.ensureConnected(tag: tag) }
    func openURL(_ url: String) -> String? { base.openURL(url) }
    func touch(_ command: TouchCommand) -> Result<TouchOutcome, TouchSessionError> {
        lock.withLock { touchLog.append(command) }
        return base.touch(command)
    }
    func gesture(_ request: GestureRequest) -> String? { base.gesture(request) }
    func holdKeys(_ request: HeldKeysRequest) -> String? { base.holdKeys(request) }
}
