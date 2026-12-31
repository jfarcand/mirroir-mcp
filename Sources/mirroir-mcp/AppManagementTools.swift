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
// ABOUTME: Registers the reset_app MCP tool for force-quitting apps via the App Switcher.
// ABOUTME: Launches the app first via Spotlight (handles localization), then dismisses its card.

import Foundation
import HelperLib

extension MirroirMCP {
    static func registerAppManagementTools(
        server: MCPServer,
        registry: TargetRegistry,
        policy: PermissionPolicy
    ) {
        // reset_app — force-quit an app via the App Switcher
        server.registerTool(MCPToolDefinition(
            name: "reset_app",
            description: """
                Force-quit an app on the mirrored iPhone by launching it via Spotlight \
                (which handles localization), opening the App Switcher where the \
                just-launched app is the centered card, and swiping it up to dismiss. \
                Use this before launch_app to ensure a fresh start.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([
                    "name": .object([
                        "type": .string("string"),
                        "description": .string("The app name to force-quit"),
                    ])
                ]),
                "required": .array([.string("name")]),
            ],
            handler: { args in
                let ctx: TargetContext
                switch registry.resolveForTool(args, requiring: .resetApp) {
                case .resolved(let resolved): ctx = resolved
                case .refused(let refusal): return refusal
                }
                guard let menuBridge = ctx.bridge as? (any MenuActionCapable) else {
                    return .error("Target '\(ctx.name)' does not support reset_app")
                }
                guard let appName = args["name"]?.asString() else {
                    return .error("Missing required parameter: name (string)")
                }
                // The app is opened to bring its card forward, so it must be
                // one this policy lets open, as the reset_app step is checked.
                if let denial = InlineStepRunner.denial(for: .resetApp(appName: appName), policy: policy) {
                    return .error(denial)
                }
                if let error = CallerInput.$ownProcedure.withValue(.tapAndType, operation: {
                    AppSwitcherDismissal.forceQuit(
                        appName: appName,
                        input: ctx.input,
                        bridge: ctx.bridge,
                        menuBridge: menuBridge,
                        describer: ctx.ocrDescriber
                    )
                }) {
                    return .error(error)
                }
                return .text("Force-quit '\(appName)'")
            }
        ))
    }
}
