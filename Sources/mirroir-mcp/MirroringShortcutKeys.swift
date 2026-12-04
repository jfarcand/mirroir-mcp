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
// ABOUTME: Home, App Switcher and Spotlight by key obey those tools' permissions, not press_key's.

import CoreGraphics
import HelperLib

/// iPhone Mirroring's View menu shortcuts. A `press_key` that sends one does
/// what `press_home`, `press_app_switcher` or `spotlight` does, so it is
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

    /// The tool each shortcut key does the work of.
    static let tools: [String: String] = [
        home: "press_home", appSwitcher: "press_app_switcher", spotlight: "spotlight",
    ]

    /// The same three, by the keycode `hold_keys` holds (kVK_ANSI_1, 2, 3).
    static let toolsByKeycode: [UInt16: String] = [0x12: "press_home", 0x13: "press_app_switcher", 0x14: "spotlight"]

    /// The tool a key press with `modifiers` does the work of, or nil when it
    /// is no shortcut.
    static func equivalentTool(key: String, modifiers: [String]) -> String? {
        guard modifiers.contains(where: { $0.lowercased() == modifier }) else { return nil }
        return tools[key.lowercased()]
    }

    /// The tools a call to `tool` with `arguments` is checked as: each tool a
    /// shortcut it sends does the work of, or `tool` itself when it sends none.
    /// A `hold_keys` holding Command with several digits is checked as each.
    static func checkedTools(_ tool: String, arguments: [String: JSONValue]) -> [String] {
        let equivalents: [String]
        switch tool {
        case "press_key":
            equivalents = arguments["key"]?.asString().flatMap {
                equivalentTool(key: $0, modifiers: arguments["modifiers"]?.asStringArray() ?? [])
            }.map { [$0] } ?? []
        case "hold_keys":
            guard case .success(let request) = MirroirMCP.parseHoldKeys(arguments),
                  request.keys.contains(where: { $0.modifier == .maskCommand }) else { return [tool] }
            equivalents = request.keys.compactMap { toolsByKeycode[$0.keycode] }
        default:
            equivalents = []
        }
        return equivalents.isEmpty ? [tool] : equivalents
    }
}
