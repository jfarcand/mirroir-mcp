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
// ABOUTME: Reads the action and the label to wait for, then runs them as a measure step (MeasureCall).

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
                guard let actionStr = args["action"]?.asString() else {
                    return .error("Missing required parameter: action (string)")
                }
                guard let until = args["until"]?.asString() else {
                    return .error("Missing required parameter: until (string)")
                }

                // The tool's own default wait; a skill's measure: step waits
                // as long as its run's wait_for timeout.
                let maxSeconds = args["max_seconds"]?.asNumber() ?? EnvConfig.defaultMeasureTimeoutSeconds
                let name = args["name"]?.asString() ?? "measure"

                // The action is read once: what it names is what the policy
                // checks and what runs.
                let action: MeasureAction
                switch MeasureAction.parse(actionStr) {
                case .success(let parsed): action = parsed
                case .failure(let refusal): return .error("Action failed: \(refusal.message)")
                }
                let step = SkillStep.measure(name: name, action: action.step, until: until, maxSeconds: maxSeconds)
                return MeasureCall.run(step, ctx: ctx, registry: registry, policy: policy, call: context.call)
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
        /// policy is asked about (`InlineStepRunner.denial`) and the one that runs.
        var step: SkillStep {
            switch self {
            case .tap(let label): return .tap(label: label)
            case .launch(let appName): return .launch(appName: appName)
            case .pressKey(let keyName): return .pressKey(keyName: keyName, modifiers: [])
            }
        }
    }
}
