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
// ABOUTME: One row per MCP tool: whether it only observes, and if it changes something, whether it can destroy data,
// ABOUTME: repeats to the same state, or stays on this Mac. PermissionPolicy and the tool annotations read it.

/// What a tool does, as the permission policy and the MCP annotations need it.
public struct ToolTraits: Sendable, Equatable {
    /// Observation only: visible and allowed without a permission.
    public let readOnly: Bool
    /// Can change data in an app or on the device, not only move between screens.
    public let destructive: Bool
    /// Leaves the same state however often it is called with the same arguments.
    public let idempotent: Bool
    /// Touches only files on this Mac, never the phone or another target.
    public let closedWorld: Bool

    /// A tool that only observes the phone or another target.
    public static let reads = reads(closedWorld: false)

    /// A tool that only observes; `closedWorld` when what it reads is files on this Mac.
    public static func reads(closedWorld: Bool) -> ToolTraits {
        ToolTraits(readOnly: true, destructive: false, idempotent: true, closedWorld: closedWorld)
    }

    /// A tool that changes something on the phone, may destroy data, and is not idempotent.
    public static let changes = changes()

    /// A tool that changes something, with the traits that differ from `changes`.
    public static func changes(destructive: Bool = true, idempotent: Bool = false,
                               closedWorld: Bool = false) -> ToolTraits {
        ToolTraits(readOnly: false, destructive: destructive, idempotent: idempotent, closedWorld: closedWorld)
    }

    /// Every tool the server registers. A tool missing here is treated as
    /// destructive and acting on the outside world.
    public static let byTool: [String: ToolTraits] = [
        "screenshot":         .reads,
        "describe_screen":    .reads,
        "start_recording":    .reads,
        "stop_recording":     .reads,
        "get_orientation":    .reads,
        "status":             .reads,
        "check_health":       .reads,
        "list_targets":       .reads(closedWorld: true),
        "list_skills":        .reads(closedWorld: true),
        "get_skill":          .reads(closedWorld: true),
        "calibrate_component": .reads,
        "classify_screen":    .reads,
        "get_notes":          .reads(closedWorld: true),
        "listen":             .reads,
        "notifications":      .reads,
        "tap":                .changes,
        "swipe":              .changes,
        "drag":               .changes,
        "type_text":          .changes,
        "press_key":          .changes,
        "long_press":         .changes,
        "double_tap":         .changes,
        "touch":              .changes,
        "pinch":              .changes,
        "rotate":             .changes,
        "hold_keys":          .changes,
        "shake":              .changes,
        "launch_app":         .changes(destructive: false, idempotent: true),
        "open_url":           .changes,
        "press_home":         .changes(destructive: false, idempotent: true),
        "press_app_switcher": .changes(destructive: false),
        "press_back":         .changes,
        "spotlight":          .changes(destructive: false),
        "scroll_to":          .changes(destructive: false),
        "scroll_to_top":      .changes(destructive: false, idempotent: true),
        "read_clipboard":     .changes,
        "reset_app":          .changes,
        "restart_mirroring":  .changes,
        "measure":            .changes,
        "set_network":        .changes(idempotent: true),
        "switch_target":      .changes(destructive: false, idempotent: true),
        "record_step":        .changes(destructive: false),
        "save_compiled":      .changes,
        "generate_skill":     .changes,
        "run_steps":          .changes,
        "save_note":          .changes(destructive: false, closedWorld: true),
        "open_notification":  .changes(destructive: false),
    ]

    /// The names of the tools whose traits satisfy `predicate`.
    static func tools(where predicate: (ToolTraits) -> Bool) -> Set<String> {
        Set(byTool.filter { predicate($0.value) }.keys)
    }
}
