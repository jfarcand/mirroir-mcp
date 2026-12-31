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
// ABOUTME: iPhone Mirroring's Cmd+1/2/3 shortcuts, and the tool a press_key sending one is checked as.
// ABOUTME: Home, App Switcher, Spotlight and Control Center by key obey those tools' permissions, not press_key's.

import CoreGraphics
import HelperLib

/// iPhone Mirroring's View menu shortcuts. A `press_key` that sends one does
/// what `press_home`, `press_app_switcher`, `spotlight` or `set_network` does, so it is
/// checked as that tool: a caller denied Spotlight cannot reach it by key.
enum MirroringShortcutKeys {

    /// Cmd+1: the Home Screen.
    static let home = "1"
    /// Cmd+2: the App Switcher.
    static let appSwitcher = "2"
    /// Cmd+3: Spotlight.
    static let spotlight = "3"

    /// The modifier the shortcuts are sent with.
    static let modifier = "command"

    /// The tool each shortcut key does the work of, by the keycode sent
    /// (kVK_ANSI_1 to 4): what `hold_keys` holds and `press_key` posts.
    static let toolsByKeycode: [UInt16: String] = [
        0x12: "press_home", 0x13: "press_app_switcher", 0x14: "spotlight", controlCenterKeycode: "set_network",
    ]

    /// Cmd+4, Control Center, whose switches `set_network` presses (kVK_ANSI_4).
    static let controlCenterKeycode: UInt16 = 0x15

    /// Whether `keycode` with Command leaves the app in front for a screen that opens every app.
    static func leavesApp(_ keycode: UInt16?) -> Bool {
        keycode.map { $0 != controlCenterKeycode && toolsByKeycode[$0] != nil } ?? false
    }

    /// The tool a key press with `modifiers` does the work of, or nil when it
    /// is no shortcut.
    static func equivalentTool(key: String, modifiers: [String]) -> String? {
        guard modifiers.contains(where: { $0.lowercased() == modifier }) else { return nil }
        // By the keycode the press posts, so a character on the same key
        // ("!" for "1") is the same shortcut.
        return CGKeyMap.keycode(named: key).flatMap { toolsByKeycode[$0] }
    }

    /// The tools a key press with `modifiers` is checked as. Command with 1 to 4
    /// and nothing else is the shortcut's tool alone; with another
    /// modifier it is also a `press_key`, which is what sends the rest.
    static func pressKeyTools(key: String, modifiers: [String]) -> [String] {
        guard let equivalent = equivalentTool(key: key, modifiers: modifiers) else { return [pressKeyTool] }
        let shortcutAlone = modifiers.allSatisfy { $0.lowercased() == modifier }
        return shortcutAlone ? [equivalent] : [pressKeyTool, equivalent]
    }

    /// The tool that presses a key.
    static let pressKeyTool = "press_key"

    /// The tools a call to `tool` with `arguments` is checked as: each tool a
    /// shortcut it sends does the work of, and `tool` itself when it sends
    /// anything more than those shortcuts, or none of them. A `hold_keys`
    /// holding Command with several digits is checked as each; holding another
    /// key with them, or dragging, it is a `hold_keys` too.
    static func checkedTools(_ tool: String, arguments: [String: JSONValue]) -> [String] {
        switch tool {
        case pressKeyTool:
            guard let key = arguments["key"]?.asString() else { return [tool] }
            return pressKeyTools(key: key, modifiers: arguments["modifiers"]?.asStringArray() ?? [])
        case HeldKeysRequest.toolName:
            guard case .success(let request) = MirroirMCP.parseHoldKeys(arguments),
                  request.keys.contains(where: { $0.modifier == .maskCommand }) else { return [tool] }
            let equivalents = request.keys.compactMap { toolsByKeycode[$0.keycode] }
            guard !equivalents.isEmpty else { return [tool] }
            let shortcutsAlone = request.drag == nil && request.keys.allSatisfy {
                $0.modifier == .maskCommand || toolsByKeycode[$0.keycode] != nil
            }
            return shortcutsAlone ? equivalents : [tool] + equivalents
        default:
            return [tool]
        }
    }
}
