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
// ABOUTME: Registers navigation-related MCP tools: launch_app, open_url, press_home, press_app_switcher, press_back, spotlight.
// ABOUTME: Each tool maps MCP JSON-RPC calls to the bridge and input subsystems for app navigation.

import Foundation
import HelperLib

extension MirroirMCP {
    static func registerNavigationTools(
        server: MCPServer,
        registry: TargetRegistry,
        policy: PermissionPolicy
    ) {
        // launch_app — open an app by name via Spotlight search
        server.registerTool(MCPToolDefinition(
            name: "launch_app",
            description: """
                Launch an app on the mirrored iPhone by name using Spotlight search. \
                With macSpotlightLaunch on (macOS 27), it first opens the app from the Mac's Spotlight, whose \
                "<name>.app — From iPhone" row it clicks only when the name matches \
                whole, and confirms the iPhone screen changed; a Mac app with the same \
                name hides that row. Otherwise it opens the iPhone's Spotlight, types the app name, confirms by OCR that the name \
                appeared, and opens the top result only when it is an app, tapping its \
                tile; with no app behind the name (not installed) it fails without \
                opening anything. If Spotlight never shows the typed name (on iOS 26 \
                it can take typing only once per iPhone Mirroring session), it closes \
                Spotlight and opens the app from the Home Screen icon whose label is \
                exactly the name on the page Home shows; other pages, folders, the Dock \
                and the App Library are not searched. The app name should match the display \
                name shown on the iPhone home screen.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([
                    "name": .object([
                        "type": .string("string"),
                        "description": .string("The app name to search for and launch"),
                    ])
                ]),
                "required": .array([.string("name")]),
            ],
            handler: { args in
                let ctx: TargetContext
                switch registry.resolveForTool(args, requiring: .launchApp) {
                case .resolved(let resolved): ctx = resolved
                case .refused(let refusal): return refusal
                }
                let input = ctx.input

                guard let appName = args["name"]?.asString() else {
                    return .error("Missing required parameter: name (string)")
                }

                // The launch_app step's check, which a call forwarded to another
                // Mac passes too (`ForwardedCallCheck`).
                let step = SkillStep.launch(appName: appName)
                let denial = AskedLaunch.refusal(for: [step], policy: policy)
                    ?? InlineStepRunner.denial(for: step, policy: policy)
                DebugLog.log("permission", "launch_app(\(appName))=\(denial == nil ? "allowed" : "denied")")
                if let denial {
                    return .error(denial)
                }

                if let error = input.launchApp(name: appName) {
                    return .error(error)
                }
                return LaunchAppConfirmation.outcome(
                    appName: appName, describer: ctx.ocrDescriber,
                    windowHeight: ctx.bridge.getWindowInfo().map { Double($0.size.height) }
                )
            }
        ))

        // open_url — open a URL in Safari on the iPhone
        server.registerTool(MCPToolDefinition(
            name: "open_url",
            description: """
                Open a URL in Safari on the mirrored iPhone. \
                Launches Safari, selects the address bar, types the URL, \
                and navigates to it. Works with any URL including http, https, \
                and deep links; while blockedApps, askApps or driving mode is set, only http and https.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([
                    "url": .object([
                        "type": .string("string"),
                        "description": .string("The URL to open (e.g., https://example.com)"),
                    ])
                ]),
                "required": .array([.string("url")]),
            ],
            handler: { args in
                let ctx: TargetContext
                switch registry.resolveForTool(args, requiring: .openURL) {
                case .resolved(let resolved): ctx = resolved
                case .refused(let refusal): return refusal
                }
                let input = ctx.input

                guard let url = args["url"]?.asString() else {
                    return .error("Missing required parameter: url (string)")
                }
                if let denial = InlineStepRunner.denial(for: .openURL(url: url), policy: policy) {
                    return .error(denial)
                }

                if let error = input.openURL(url) {
                    return .error(error)
                }
                return .text("Opened URL: \(url)")
            }
        ))

        // press_home — navigate to iPhone home screen
        server.registerTool(MCPToolDefinition(
            name: "press_home",
            description: """
                Press the Home button on the mirrored iPhone, returning to the home screen. \
                Equivalent to swiping up from the bottom on a Face ID device. Home is \
                pressed again when it brings back Spotlight (iOS does after an app \
                opened from it) or leaves the screen unchanged.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([:]),
            ],
            handler: { args in
                let ctx: TargetContext
                switch registry.resolveForTool(args, requiring: .pressHome) {
                case .resolved(let resolved): ctx = resolved
                case .refused(let refusal): return refusal
                }
                let outcome = MirroringMenuCommand.pressHome(
                    bridge: ctx.bridge, input: ctx.input, describer: ctx.describer)
                if case .failed = outcome { return .error(outcome.report) }
                return .text(outcome.report)
            }
        ))

        // press_app_switcher — open the iPhone app switcher
        server.registerTool(MCPToolDefinition(
            name: "press_app_switcher",
            description: """
                Open the App Switcher on the mirrored iPhone, showing recently used apps. \
                From here you can swipe between apps or swipe up to close them.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([:]),
            ],
            handler: { args in
                let ctx: TargetContext
                switch registry.resolveForTool(args, requiring: .pressAppSwitcher) {
                case .resolved(let resolved): ctx = resolved
                case .refused(let refusal): return refusal
                }
                if let error = MirroringMenuCommand.appSwitcher.press(bridge: ctx.bridge, input: ctx.input) {
                    return .error(error)
                }
                return .text("Opened App Switcher")
            }
        ))

        // press_back — go back one screen with the target's backtracker
        server.registerTool(MCPToolDefinition(
            name: "press_back",
            description: """
                Navigate back one screen. On the mirrored iPhone it taps the "<" \
                back chevron OCR finds in the top navigation bar, or the usual \
                back-button point when OCR finds none; iOS apps do not implement \
                Cmd+[ (the key arrives and nothing handles it), so a tap is the \
                way back. On a macOS app target it presses Cmd+[. The reply says \
                which was done and whether the screen changed; a press that left \
                the screen unchanged is an error.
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
                return BackNavigation.pressBack(ctx)
            }
        ))

        // spotlight — open iPhone Spotlight search
        server.registerTool(MCPToolDefinition(
            name: "spotlight",
            description: """
                Open Spotlight search on the mirrored iPhone. \
                After opening, use type_text to enter a search query.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([:]),
            ],
            handler: { args in
                let ctx: TargetContext
                switch registry.resolveForTool(args, requiring: .spotlight) {
                case .resolved(let resolved): ctx = resolved
                case .refused(let refusal): return refusal
                }
                if let error = MirroringMenuCommand.openSpotlight(
                    bridge: ctx.bridge, input: ctx.input, describer: ctx.describer) {
                    return .error(error)
                }
                return .text("Opened Spotlight search")
            }
        ))
    }
}
