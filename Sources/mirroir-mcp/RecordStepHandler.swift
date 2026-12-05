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
// ABOUTME: record_step's logic: reads one recorded step's observed data, checks it, and adds it to the session.
// ABOUTME: A step the skill grammar cannot replay is still recorded, with a note saying `mirroir test` refuses it.

import Foundation
import HelperLib

/// The business logic behind `record_step`; `CompilationTools` owns its schema.
enum RecordStepHandler {

    /// Handle one `record_step` call: add the step to `session`, with the
    /// hints replay uses, reading the screen it left from `target`.
    static func handle(
        args: [String: JSONValue], session: CompilationSession, target: any Target
    ) -> MCPToolResult {
        guard let stepIndex = args["step_index"]?.asInt() else {
            return .error("Missing required parameter: step_index (integer)")
        }
        guard stepIndex >= 0 else {
            return .error("step_index must be 0 or more, got \(stepIndex)")
        }
        guard let recordedType = args["type"]?.asString() else {
            return .error("Missing required parameter: type (string)")
        }

        let label = args["label"]?.asString()
        // Replay rebuilds the step from type and label. A step done with a tool
        // that has no skill step type (press_back, double_tap, ...) is still
        // recorded, so an MCP compile completes, but `mirroir test` cannot replay
        // it and refuses the skill with this reason.
        let parsed = SkillParser.parseStep(key: recordedType, rawValue: label ?? "")
        let replayNote = InvalidStepGate.unreadable(parsed).map {
            " Note: `mirroir test` cannot replay this step (\($0.reason))."
        } ?? ""
        // Store the canonical type (an alias such as press_home becomes home),
        // so hints and replay agree on what the step is.
        let stepType = parsed.typeKey
        let tapX = args["tap_x"]?.asNumber()
        let tapY = args["tap_y"]?.asNumber()
        let matchStrategy = args["match_strategy"]?.asString()
        let elapsedMs = args["elapsed_ms"]?.asInt()
        let scrollCount = args["scroll_count"]?.asInt()
        // Stored as replay reads it: lower-case, and one of the four.
        let scrollDirection = args["scroll_direction"]?.asString()?.lowercased()
        if let scrollDirection, ScrollDirection(rawValue: scrollDirection) == nil {
            return .error("scroll_direction must be one of \(ScrollDirection.names); "
                + "got '\(scrollDirection)'")
        }
        if let elapsedMs, !(0...CompiledStepExecutor.maxRecordedDelayMs).contains(elapsedMs) {
            return .error("elapsed_ms must be between 0 and \(CompiledStepExecutor.maxRecordedDelayMs), "
                + "got \(elapsedMs)")
        }
        if let scrollCount, !(1...ScrollingRead.maxScrolls).contains(scrollCount) {
            return .error("scroll_count must be between 1 and \(ScrollingRead.maxScrolls), got \(scrollCount)")
        }

        // The screen this step left on display is kept for the next step to
        // start from. A tap by coordinates alone has no label for replay to
        // check, so that screen is also the destination replay must reach.
        let coordinateOnlyTap = stepType == "tap" && (label ?? "").isEmpty
            && tapX != nil && tapY != nil
        let arrival: ScreenFingerprint?
        switch ArrivalCheck.observe(stepIndex: stepIndex,
                                    coordinateOnlyTap: coordinateOnlyTap,
                                    session: session, target: target) {
        case .success(let fingerprint): arrival = fingerprint
        case .failure(let refusal): return .error(refusal.reason)
        }
        let hints = RecordedStepRules.deriveHints(
            type: stepType, label: label, tapX: tapX, tapY: tapY,
            matchStrategy: matchStrategy,
            elapsedMs: elapsedMs, scrollCount: scrollCount,
            scrollDirection: scrollDirection, arrival: arrival)

        let step = CompiledStep(
            index: stepIndex, type: stepType,
            label: label, hints: hints)
        session.record(step)

        let actionDesc: String
        if let hints {
            actionDesc = hints.compiledAction.rawValue
        } else {
            actionDesc = "AI-only (no hints)"
        }
        return .text("Recorded step \(stepIndex): \(stepType) '\(label ?? "")' (\(actionDesc))"
            + replayNote)
    }
}
