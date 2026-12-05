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
// ABOUTME: Registers info-related MCP tools: get_orientation, check_health, status.
// ABOUTME: Each tool parses its call and delegates; MirroringHealth builds the check_health and status reports.

import Foundation
import HelperLib

extension MirroirMCP {
    /// `updateNotice` says when a newer release is published (nil when current):
    /// `UpdateCheck.liveNotice` in the server, a fixed answer in tests.
    /// `inputGrants` reports the grants input needs: `InputGrantCheck.live` in
    /// the server, fixed checks in tests, which run without the Mac's grants.
    /// `makeTextRecognizer` builds the engine check_health's self-test reads its
    /// probe with: `buildTextRecognizer` in the server, a stub in tests, which
    /// would otherwise load Apple Vision's model in every test process.
    static func registerInfoTools(
        server: MCPServer,
        registry: TargetRegistry,
        updateNotice: @escaping @Sendable () -> String?,
        inputGrants: @escaping @Sendable () -> [DoctorCheck],
        makeTextRecognizer: @escaping @Sendable () -> any TextRecognizing
    ) {
        // get_orientation — report device orientation
        server.registerTool(MCPToolDefinition(
            name: "get_orientation",
            description: """
                Get the current device orientation of the mirrored iPhone. \
                Returns "portrait" or "landscape" based on the mirroring \
                window dimensions. Useful for adapting touch coordinates \
                and understanding the current screen layout.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([:]),
            ],
            handler: { args in
                let ctx: TargetContext
                switch registry.resolveForTool(args) {
                case .resolved(let resolved): ctx = resolved
                case .refused(let refusal): return refusal
                }
                let bridge = ctx.bridge

                // One live read: orientation and size come from the same
                // window snapshot, so a rotation between two reads cannot
                // pair one orientation with the other orientation's size.
                guard let info = bridge.getWindowInfo() else {
                    return .error(
                        "Cannot determine orientation. Is target '\(ctx.name)' running?")
                }
                let sizeDesc = "\(Int(info.size.width))x\(Int(info.size.height))"

                return .text(
                    "Orientation: \(info.orientation.rawValue) (window: \(sizeDesc))")
            }
        ))

        // check_health — single diagnostic tool for setup debugging
        server.registerTool(MCPToolDefinition(
            name: "check_health",
            description: """
                Run a comprehensive health check of the iPhone Mirroring setup. \
                Checks mirroring window state, screen capture availability, \
                the Accessibility and event-posting grants input needs, and \
                the keyboardLayout setting. \
                Use this to diagnose setup issues in a single call.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([:]),
            ],
            handler: { args in
                let ctx: TargetContext
                switch registry.resolveForTool(args) {
                case .resolved(let resolved): ctx = resolved
                case .refused(let refusal): return refusal
                }
                return .text(MirroringHealth.checkHealth(
                    ctx: ctx, updateNotice: updateNotice, inputGrants: inputGrants,
                    makeTextRecognizer: makeTextRecognizer))
            }
        ))

        // status — get the current mirroring connection state
        server.registerTool(MCPToolDefinition(
            name: "status",
            description: """
                Get the current status of the iPhone Mirroring connection. \
                Returns whether the app is running, connected, paused, or has no window.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([:]),
            ],
            handler: { args in
                let ctx: TargetContext
                switch registry.resolveForTool(args) {
                case .resolved(let resolved): ctx = resolved
                case .refused(let refusal): return refusal
                }
                return .text(MirroringHealth.status(ctx: ctx, updateNotice: updateNotice))
            }
        ))
    }
}
