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
// ABOUTME: What a recorded step stores and whether it can replay: its label with ${VAR} placeholders put back,
// ABOUTME: the replay hints derived from how it was performed, and the problems that stop a SKILL.md replay.

import Foundation
import HelperLib

/// The rules record_step and save_compiled apply to a recorded step.
enum RecordedStepRules {

    /// The label save_compiled writes for a recorded step: each value the skill takes
    /// from a `${VAR}` in `source` is swapped back for that placeholder. A step that
    /// rebuilds whole is rewritten field by field into its replay value; any other
    /// label is kept as recorded, with a whole-value match still swapped.
    static func storedLabel(_ label: String, type: String, source: String) -> String {
        let parsed = SkillParser.parseStep(key: type, rawValue: label)
        guard recordProblem(parsed) == nil,
              InvalidStepGate.unreadable(parsed) == nil,
              let rewritten = parsed
                .mappingValues({ EnvPlaceholders.placeholder(resolvingTo: $0, in: source) ?? $0 })
                .replayValue else {
            return EnvPlaceholders.placeholder(resolvingTo: label, in: source) ?? label
        }
        return rewritten
    }

    /// What keeps recorded steps from replaying as a SKILL.md, one line per step:
    /// each must rebuild, from its type and label, into a step that can run.
    /// A tap recorded by coordinates alone needs no label: it replays from its hint.
    static func skillMdReplayProblems(_ steps: [CompiledStep]) -> [String] {
        steps.compactMap { step in
            let parsed = SkillParser.parseStep(key: step.type, rawValue: step.label ?? "")
            if case .tap(let label) = parsed, label.isEmpty,
               step.hints?.compiledAction == .tap, step.hints?.tapX != nil, step.hints?.tapY != nil {
                return nil
            }
            return recordProblem(parsed).map { "step \(step.index) (\(step.type)): \($0)" }
        }
    }

    /// Why a recorded step cannot be replayed, or nil when it can: the parser could not
    /// read it, or a measure has no action to run or no element to wait for.
    static func recordProblem(_ step: SkillStep) -> String? {
        switch step {
        case .invalid(_, let reason):
            // A type with no skill step: recorded for the MCP side, refused by
            // `mirroir test` with its reason. Re-recording cannot change it. Any
            // other invalid value (a malformed target selector) can be recorded again.
            return reason == SkillParser.unknownStepTypeReason ? nil : reason
        case .skipped(let stepType, let reason):
            // An AI-only step is recorded without hints; any other skipped step is a
            // value the parser could not use (e.g. a drag without from/to).
            return SkillParser.aiOnlyStepTypes.contains(stepType) ? nil : reason
        case .launch(let value), .tap(let value), .type(let value), .swipe(let value),
             .waitFor(let value, _), .assertVisible(let value), .assertNotVisible(let value),
             .openURL(let value), .resetApp(let value), .setNetwork(let value),
             .scrollTo(let value, _, _), .longPress(let value, _):
            return value.isEmpty
                ? "a \(step.typeKey) step needs its value in `label` (the element, app, text, ...)"
                : nil
        case .pressKey(let key, _):
            return key.isEmpty ? "a press_key step needs the key in `label`" : nil
        case .drag(let fromLabel, let toLabel):
            return fromLabel.isEmpty || toLabel.isEmpty
                ? "a drag needs both ends, `{ from: \"A\", to: \"B\" }`" : nil
        case .measure(_, let action, let until, _):
            if case .skipped = action {
                return "a measure needs an action, e.g. `{ tap: \"Login\", until: \"Dashboard\" }`"
            }
            if until.isEmpty {
                return "a measure needs `until:`, the element that ends it"
            }
            return recordProblem(action).map { "its action: \($0)" }
        case .scene:
            return "a scene step is a model loop and is never compiled"
        case .condition(_, let action), .repeatUntil(_, _, let action), .expectChange(let action):
            return recordProblem(action).map { "its action: \($0)" }
        case .clearField, .home, .shake, .screenshot, .switchTarget:
            return nil
        }
    }

    /// Derive compiled hints from the step type and observed data, as
    /// `CompileCommand` does for a step it ran. Returns nil for an AI-only step
    /// (no step kind, a free-text condition or repeat) or a scene, which cannot
    /// be compiled.
    static func deriveHints(
        type: String,
        label: String? = nil,
        tapX: Double?,
        tapY: Double?,
        matchStrategy: String?,
        elapsedMs: Int?,
        scrollCount: Int?,
        scrollDirection: String?,
        arrival: ScreenFingerprint? = nil
    ) -> StepHints? {
        guard let kind = SkillStepKind(typeKey: type) else { return nil }
        switch kind {
        case .tap:
            if let x = tapX, let y = tapY {
                return .tap(
                    x: x, y: y,
                    strategy: matchStrategy ?? "unknown", arrival: arrival)
            }
            // Tap without coordinates: replay it live, finding the element by OCR.
            // A sleep would report the step passed without tapping anything.
            return .passthrough()

        case .waitFor:
            // Replayed live: polls the screen until the element shows or its timeout
            // passes. A recorded delay would pass without looking.
            return .passthrough()

        case .assertVisible, .assertNotVisible:
            return .assertion(delayMs: elapsedMs ?? 500)

        case .scrollTo:
            let count = scrollCount ?? 1
            let direction = scrollDirection ?? ScrollDirection.down.rawValue
            return .scrollSequence(count: count, direction: direction)

        case .launch, .type, .clearField, .pressKey, .swipe, .home, .openURL, .shake,
             .resetApp, .setNetwork, .screenshot, .switchTarget, .longPress, .drag:
            return .passthrough()

        case .measure:
            // Replayed live: a sleep would pass without running the action or the check.
            return .passthrough()

        case .condition, .repeatUntil:
            // A one-line check runs live, deciding at replay time whether its action
            // runs; a free-text condition or repeat is AI-only.
            return SkillParser.parseStep(key: type, rawValue: label ?? "").kind == nil
                ? nil : .passthrough()

        case .expectChange:
            // Replayed live: whether the action changed the screen is decided at replay time.
            return .passthrough()

        case .scene:
            // A scene is a model loop: never compiled.
            return nil
        }
    }
}
