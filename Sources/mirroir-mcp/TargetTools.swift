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
// ABOUTME: Registers the list_targets and switch_target MCP tools.
// ABOUTME: Allows LLMs to discover configured targets and switch the active target.

import Foundation
import HelperLib

extension MirroirMCP {
    static func registerTargetTools(
        server: MCPServer,
        registry: TargetRegistry
    ) {
        // list_targets — show all configured targets with status
        server.registerTool(MCPToolDefinition(
            name: "list_targets",
            description: """
                Lists all configured targets with status, window size, and which is active. \
                Targets are window automation endpoints (iPhone Mirroring, macOS app windows). \
                Each line names the tools that do not exist on that target: calling one \
                returns "unsupported" and sends nothing.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([:]),
            ],
            handler: { _ in
                let active = registry.activeRemoteName ?? registry.activeTargetName
                var lines: [String] = []

                for ctx in registry.allTargets where registry.refusal(ofUsing: ctx) == nil {
                    let isActive = ctx.name == active ? " (active)" : ""
                    let state = ctx.bridge.getState()
                    let sizeDesc: String
                    if let info = ctx.bridge.getWindowInfo() {
                        sizeDesc = "\(Int(info.size.width))x\(Int(info.size.height))"
                    } else {
                        sizeDesc = "no window"
                    }
                    let unsupported = ctx.profile.unsupportedOperations.map(\.rawValue)
                    let tools = unsupported.isEmpty
                        ? "every tool"
                        : "unsupported here: \(unsupported.joined(separator: ", "))"
                    lines.append("- \(ctx.name)\(isActive): \(state) (\(sizeDesc)) "
                        + "[\(ctx.profile.displayName); \(tools)]")
                }

                for remote in registry.remotes.values.sorted(by: { $0.name < $1.name })
                where TargetRegistry.otherTargetRefusal(remote.name) == nil {
                    let isActive = remote.name == active ? " (active)" : ""
                    lines.append("- \(remote.name)\(isActive): remote at \(remote.url.absoluteString) "
                        + "[another Mac's mirroir-mcp serve; its own tools and state]")
                }

                return .text(lines.joined(separator: "\n"))
            }
        ))

        // switch_target — change the active target
        server.registerTool(MCPToolDefinition(
            name: "switch_target",
            description: """
                Changes the active target for subsequent calls. \
                Use list_targets to see available targets.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([
                    "target": .object([
                        "type": .string("string"),
                        "description": .string("Name of the target to switch to"),
                    ])
                ]),
                "required": .array([.string("target")]),
            ],
            handler: { args in
                guard let name = args["target"]?.asString() else {
                    return .error("Missing required parameter: target (string)")
                }

                if registry.switchActive(to: name) {
                    if let remote = registry.remotes[name] {
                        return .text("Switched active target to '\(name)': calls now go to the "
                            + "mirroir-mcp serve at \(remote.url.absoluteString)")
                    }
                    return .text("Switched active target to '\(name)'")
                }

                let available = registry.allTargetNames.joined(separator: ", ")
                return .error("Unknown target '\(name)'. Available: \(available)")
            }
        ))
    }
}
