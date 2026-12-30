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
// ABOUTME: Decorator over InputProviding that refuses every input while the owner's pause is set.
// ABOUTME: The last line of the pause: whatever sends input (a tool, an exploration, a test) passes through it.

import Foundation

/// Wraps an `InputProviding` and checks `OwnerPause` before each action, so a
/// pause set while an exploration, a test run or a recording is under way
/// stops it at its next input. Lifting a held finger (`touch` end or cancel)
/// is always let through: a pause must never leave the button down.
final class PausableInput: InputProviding, @unchecked Sendable {
    private let wrapped: InputProviding
    private let state: @Sendable () -> OwnerPause.State?
    private let asking: @Sendable () -> Bool

    /// - Parameters:
    ///   - state: the pause in force; the pause file outside tests.
    ///   - asking: whether a question to the owner is open; its lock file outside tests.
    init(wrapping input: InputProviding,
         state: @escaping @Sendable () -> OwnerPause.State? = { OwnerPause.current() },
         asking: @escaping @Sendable () -> Bool = { OpenQuestion.isOpen() }) {
        self.wrapped = input
        self.state = state
        self.asking = asking
    }

    /// The refusal for an action of `tool` while input is held, or nil.
    private func refusal(_ tool: String) -> String? {
        InputHold.refusal(tools: [tool], pause: state(), asking: asking())
    }

    func tap(x: Double, y: Double, cursorMode: CursorMode?) -> String? {
        refusal("tap") ?? wrapped.tap(x: x, y: y, cursorMode: cursorMode)
    }

    func swipe(fromX: Double, fromY: Double, toX: Double, toY: Double,
               durationMs: Int, cursorMode: CursorMode?) -> String? {
        refusal("swipe") ?? wrapped.swipe(fromX: fromX, fromY: fromY, toX: toX, toY: toY,
                                          durationMs: durationMs, cursorMode: cursorMode)
    }

    func drag(fromX: Double, fromY: Double, toX: Double, toY: Double,
              durationMs: Int, cursorMode: CursorMode?) -> String? {
        refusal("drag") ?? wrapped.drag(fromX: fromX, fromY: fromY, toX: toX, toY: toY,
                                        durationMs: durationMs, cursorMode: cursorMode)
    }

    func longPress(x: Double, y: Double, durationMs: Int, cursorMode: CursorMode?) -> String? {
        refusal("long_press") ?? wrapped.longPress(x: x, y: y, durationMs: durationMs, cursorMode: cursorMode)
    }

    func doubleTap(x: Double, y: Double, cursorMode: CursorMode?) -> String? {
        refusal("double_tap") ?? wrapped.doubleTap(x: x, y: y, cursorMode: cursorMode)
    }

    func shake() -> TypeResult {
        refused("shake") ?? wrapped.shake()
    }

    func typeText(_ text: String) -> TypeResult {
        refused("type_text") ?? wrapped.typeText(text)
    }

    func rememberKeyboardLayout(_ name: String) -> String? {
        wrapped.rememberKeyboardLayout(name)
    }

    func pressKey(keyName: String, modifiers: [String]) -> TypeResult {
        refused("press_key") ?? wrapped.pressKey(keyName: keyName, modifiers: modifiers)
    }

    func launchApp(name: String) -> String? {
        refusal("launch_app") ?? wrapped.launchApp(name: name)
    }

    func openURL(_ url: String) -> String? {
        refusal("open_url") ?? wrapped.openURL(url)
    }

    /// Freeing a paused session presses buttons in the mirroring window, so
    /// it waits for the owner too.
    func ensureConnected(tag: String) -> String? {
        refusal(tag) ?? wrapped.ensureConnected(tag: tag)
    }

    func touch(_ command: TouchCommand) -> Result<TouchOutcome, TouchSessionError> {
        switch command {
        case .end, .cancel:
            return wrapped.touch(command)
        case .begin, .move:
            if let message = refusal("touch") { return .failure(.rejected(message)) }
            return wrapped.touch(command)
        }
    }

    func gesture(_ request: GestureRequest) -> String? {
        refusal("pinch") ?? wrapped.gesture(request)
    }

    func holdKeys(_ request: HeldKeysRequest) -> String? {
        refusal("hold_keys") ?? wrapped.holdKeys(request)
    }

    /// `refusal` as a failed `TypeResult`.
    private func refused(_ tool: String) -> TypeResult? {
        refusal(tool).map { TypeResult(success: false, error: $0) }
    }
}
