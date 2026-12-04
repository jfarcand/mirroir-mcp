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
// ABOUTME: Registers the measure MCP tool for timing screen transitions.
// ABOUTME: Executes an action then polls OCR until a target label appears, reporting duration.

import Foundation
import HelperLib

extension MirroirMCP {
    static func registerMeasureTools(
        server: MCPServer,
        registry: TargetRegistry,
        policy: PermissionPolicy
    ) {
        // measure — time how long it takes for a label to appear after an action
        server.registerTool(MCPToolDefinition(
            name: "measure",
            description: """
                Measure the time between performing an action and a target element \
                appearing on screen. Executes the action (tap, launch, etc.), then \
                polls OCR until the target label is visible. Reports the measured \
                duration and optionally fails if it exceeds a maximum threshold.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([
                    "action": .object([
                        "type": .string("string"),
                        "description": .string(
                            "Action to perform: 'tap:Label', 'launch:AppName', or 'press_key:return'"),
                    ]),
                    "until": .object([
                        "type": .string("string"),
                        "description": .string("Text label to wait for after the action"),
                    ]),
                    "max_seconds": .object([
                        "type": .string("number"),
                        "description": .string(
                            "Maximum allowed seconds (fails if exceeded). Optional."),
                    ]),
                    "name": .object([
                        "type": .string("string"),
                        "description": .string(
                            "Name for this measurement (for reporting). Optional."),
                    ]),
                ]),
                "required": .array([.string("action"), .string("until")]),
            ],
            contextualHandler: { args, context in
                let ctx: TargetContext
                switch registry.resolveForTool(args) {
                case .resolved(let resolved): ctx = resolved
                case .refused(let refusal): return refusal
                }
                let bridge = ctx.bridge
                let input = ctx.input
                let describer = ctx.ocrDescriber

                guard let actionStr = args["action"]?.asString() else {
                    return .error("Missing required parameter: action (string)")
                }
                guard let until = args["until"]?.asString() else {
                    return .error("Missing required parameter: until (string)")
                }

                let maxSeconds = args["max_seconds"]?.asNumber()
                let name = args["name"]?.asString() ?? "measure"
                // A length no wait can have is refused before the action is sent.
                let timeout = maxSeconds ?? EnvConfig.defaultMeasureTimeoutSeconds
                guard let maxPolls = MeasureBudget.polls(forSeconds: timeout) else {
                    return .error(MeasureBudget.refusal(seconds: timeout) + " No input was sent.")
                }

                // The action is read once: what it names is what the policy
                // checks and what runs.
                let action: MeasureAction
                switch MeasureAction.parse(actionStr) {
                case .success(let parsed): action = parsed
                case .failure(let refusal): return .error("Action failed: \(refusal.message)")
                }
                // The action needs the permission the same step needs in
                // run_steps, and a launch must be of an app this policy lets open.
                let step = SkillStep.measure(name: name, action: action.step, until: until, maxSeconds: maxSeconds)
                if let denial = InlineStepRunner.denial(for: step, policy: policy) {
                    return .error(denial)
                }

                // `launch:` goes through iPhone Spotlight: on a target without
                // it, the action is refused the way launch_app itself is.
                if case .launch = action,
                   let refusal = registry.refusal(of: .launchApp, on: ctx.profile, named: ctx.name) {
                    return .error(refusal)
                }

                // Execute the action
                let actionError = executeAction(action, bridge: bridge, input: input,
                                                 describer: describer, policy: policy)
                if let error = actionError {
                    return .error("Action failed: \(error)")
                }

                // Start measuring
                let measureStart = CFAbsoluteTimeGetCurrent()
                let pollIntervalUs: useconds_t = EnvConfig.measurePollIntervalUs

                for poll in 0..<maxPolls {
                    if context.call.isCancelled {
                        return .error("\(name): \(StepExecutor.cancelledMessage)")
                    }
                    context.call.report(progress: Double(poll + 1), total: Double(maxPolls))
                    if let describeResult = describer.describe(),
                       ElementMatcher.isVisible(label: until, in: describeResult.elements) {
                        let measured = CFAbsoluteTimeGetCurrent() - measureStart
                        if let max = maxSeconds, measured > max {
                            return .error(
                                "\(name): \(String(format: "%.3f", measured))s " +
                                "exceeded \(String(format: "%.1f", max))s max")
                        }
                        return .text(
                            "\(name): \(String(format: "%.3f", measured))s")
                    }
                    usleep(pollIntervalUs)
                }

                let measured = CFAbsoluteTimeGetCurrent() - measureStart
                return .error(
                    "\(name): timed out after \(String(format: "%.1f", measured))s " +
                    "waiting for '\(until)'")
            }
        ))
    }

    /// Why a `measure` action names nothing this tool runs.
    struct MeasureActionRefusal: Error, Equatable {
        let message: String
    }

    /// What a `measure` call does before it starts waiting.
    enum MeasureAction {
        case tap(label: String)
        case launch(appName: String)
        case pressKey(keyName: String)

        /// Read an action string like "tap:Label", "launch:AppName" or "press_key:return".
        static func parse(_ actionStr: String) -> Result<MeasureAction, MeasureActionRefusal> {
            guard let colonIdx = actionStr.firstIndex(of: ":") else {
                return .failure(MeasureActionRefusal(
                    message: "Invalid action format: '\(actionStr)'. Use 'tap:Label' or 'launch:AppName'."))
            }

            let actionType = String(actionStr[actionStr.startIndex..<colonIdx])
                .trimmingCharacters(in: .whitespaces)
            let actionValue = String(actionStr[actionStr.index(after: colonIdx)...])
                .trimmingCharacters(in: .whitespaces)

            switch actionType {
            case "tap": return .success(.tap(label: actionValue))
            case "launch": return .success(.launch(appName: actionValue))
            case "press_key": return .success(.pressKey(keyName: actionValue))
            default:
                return .failure(MeasureActionRefusal(
                    message: "Unknown action type: '\(actionType)'. Use tap, launch, or press_key."))
            }
        }

        /// The skill step that does the same thing: the one the permission
        /// policy is asked about (`InlineStepRunner.denial`).
        var step: SkillStep {
            switch self {
            case .tap(let label): return .tap(label: label)
            case .launch(let appName): return .launch(appName: appName)
            case .pressKey(let keyName): return .pressKey(keyName: keyName, modifiers: [])
            }
        }
    }

    /// Run `action`. A tap that lands on the icon of an app `policy` blocks, or
    /// a Return on a blocked Spotlight top hit, is refused before any input is
    /// sent (`BlockedAppTapGuard`).
    private static func executeAction(
        _ action: MeasureAction,
        bridge: any WindowBridging,
        input: any InputProviding,
        describer: any ScreenDescribing,
        policy: PermissionPolicy
    ) -> String? {
        switch action {
        case .tap(let label):
            if let refusal = BlockedAppTapGuard.refusal(
                target: .label(label), bridge: bridge, describer: describer, policy: policy) {
                return refusal
            }
            guard let describeResult = describer.describe() else {
                return "Failed to capture screen for OCR"
            }
            guard let match = ElementMatcher.findMatch(label: label,
                                                         in: describeResult.elements) else {
                return "Element '\(label)' not found on screen"
            }
            return input.tap(x: match.element.tapX, y: match.element.tapY)

        case .launch(let appName):
            return input.launchApp(name: appName)

        case .pressKey(let keyName):
            if let refusal = BlockedAppTapGuard.returnRefusal(
                pressesReturn: BlockedAppTapGuard.pressesReturn(key: keyName), describer: describer, policy: policy) {
                return refusal
            }
            let result = input.pressKey(keyName: keyName, modifiers: [])
            return result.success ? nil : (result.error ?? "Failed to press key")
        }
    }
}
