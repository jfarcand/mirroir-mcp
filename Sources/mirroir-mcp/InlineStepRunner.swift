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
// ABOUTME: Runs a list of skill steps handed over in one MCP call, through the same StepExecutor `mirroir test` uses.
// ABOUTME: Every step is checked against the permission policy before the first one runs; the run stops at the first failure.

import Foundation
import HelperLib

/// Runs skill steps that an agent has already proven, in one call, so a
/// sequence like "tap Search, type calculator, wait for Get" costs one round
/// trip instead of three. The steps use the skill grammar (`tap: Rechercher`,
/// `type: calculator`, `wait_for: Get`, `home`), parsed by `SkillParser`.
enum InlineStepRunner {

    /// What a run did: one line per step, then the text the screen shows after it.
    struct Report {
        let results: [StepResult]
        let screenText: String?
        /// How a final tap after which the screen read the same as just before
        /// it is named (its text quoted, or "the point (x, y)"), or nil.
        var unchangedTap: String?

        var failed: Bool { results.contains { $0.status.isFailure } }

        /// The report as the agent reads it.
        var text: String {
            var lines = results.enumerated().map { index, result in
                let seconds = String(format: "%.1f", result.durationSeconds)
                let message = result.message.map { " — \($0)" } ?? ""
                return "\(index + 1). \(result.status.rawValue) \(result.step.displayName) (\(seconds)s)\(message)"
            }
            if let unchangedTap {
                lines.append("")
                lines.append(InlineStepRunner.unchangedNotice(tapped: unchangedTap))
            }
            if let screenText {
                lines.append("")
                lines.append("Screen now: \(screenText)")
            }
            return lines.joined(separator: "\n")
        }
    }

    /// Why a list of steps was refused before any of them ran.
    enum Refusal: Error, Equatable {
        case empty
        case unparsable(index: Int, raw: String, reason: String)
        case notInline(index: Int, step: String)
        case denied(index: Int, step: String, reason: String)

        var message: String {
            switch self {
            case .empty:
                return "No steps given. Pass steps such as [\"tap: @324,113\", \"type: calculator\"]."
            case .unparsable(let index, let raw, let reason):
                return "Step \(index + 1) \"\(raw)\" is not a step: \(reason). Nothing was run."
            case .notInline(let index, let step):
                return "Step \(index + 1) \(step) needs an AI client or a saved skill and cannot run "
                    + "inline. Nothing was run."
            case .denied(let index, let step, let reason):
                return "Step \(index + 1) \(step) is not allowed: \(reason) Nothing was run."
            }
        }
    }

    /// Parse every raw step and check each against `policy`. A single bad or
    /// denied step refuses the whole list, so nothing runs half way.
    static func prepare(_ rawSteps: [String], policy: PermissionPolicy) -> Result<[SkillStep], Refusal> {
        guard !rawSteps.isEmpty else { return .failure(.empty) }
        var steps: [SkillStep] = []
        for (index, raw) in rawSteps.enumerated() {
            guard let step = SkillParser.parseStep(raw) else {
                return .failure(.unparsable(index: index, raw: raw, reason: "empty step"))
            }
            switch step {
            case .invalid(_, let reason):
                return .failure(.unparsable(index: index, raw: raw, reason: reason))
            case .skipped, .scene, .measure(_, .scene, _, _):
                return .failure(.notInline(index: index, step: step.displayName))
            default:
                break
            }
            if let denial = denial(for: step, policy: policy) {
                return .failure(.denied(index: index, step: step.displayName, reason: denial))
            }
            steps.append(step)
        }
        return .success(steps)
    }

    /// The first of `rawSteps` that `policy` denies, or nil. Each step is read
    /// on its own, so a step this Mac cannot read hides none after it: what a
    /// call forwarded to another Mac must pass here, whatever that Mac makes
    /// of the rest.
    static func firstDenial(in rawSteps: [String], policy: PermissionPolicy) -> Refusal? {
        for (index, raw) in rawSteps.enumerated() {
            guard let step = SkillParser.parseStep(raw), let reason = denial(for: step, policy: policy)
            else { continue }
            return .denied(index: index, step: step.displayName, reason: reason)
        }
        return nil
    }

    /// Run `steps` in order on `executor`, skipping the rest after a failure,
    /// then read the screen once. When the last step is a passing text tap
    /// and the executor reads through a `RecordingDescriber`, the read the
    /// tap was found in is compared with the read after it.
    ///
    /// The executor's call is checked before each step, so a cancel stops the
    /// run between steps and never inside one; progress is reported after each.
    static func run(_ steps: [SkillStep], executor: StepExecutor, policy: PermissionPolicy) -> Report {
        let call = executor.call
        let reads = executor.describer as? RecordingDescriber
        var results: [StepResult] = []
        var tapRead: (label: String, elements: [TapPoint])?
        var pointBefore: [Int: (label: String, elements: [TapPoint])] = [:]
        for (index, step) in steps.enumerated() {
            if call.isCancelled {
                results.append(StepResult(step: step, status: .skipped,
                                          message: StepExecutor.cancelledMessage, durationSeconds: 0))
                continue
            }
            // Any earlier failure stops the run, not only the step just before:
            // a skipped step is no failure, and the step after it must not run
            // on a screen the failed step never reached.
            if results.contains(where: { $0.status.isFailure }) {
                results.append(StepResult(step: step, status: .skipped,
                                          message: "skipped after the failure above",
                                          durationSeconds: 0))
                continue
            }
            // A point tap is found in no read, so the screen is read (as it
            // is, no wait) just before it, to compare with the read after.
            if case .tap(let label) = step, let point = TapStepPoint.parse(label),
               let before = executor.ocrDescriber.describe(settleTimeoutUs: 0) {
                pointBefore[index] = (pointName(point), before.elements)
            }
            let result = runStep(step, index: index, executor: executor, policy: policy)
            results.append(result)
            tapRead = nil
            if case .tap(let label) = step, result.status == .passed {
                if let point = pointBefore[index] {
                    tapRead = point
                } else if TapStepPoint.parse(label) == nil, let before = reads?.lastResult {
                    tapRead = ("\"\(label)\"", before.elements)
                }
            }
            call.report(progress: Double(index + 1), total: Double(steps.count), message: step.displayName)
        }
        // A cancelled run answers nobody: the closing read is not taken.
        let after = call.isCancelled ? nil : executor.describer.describe()
        var report = Report(results: results, screenText: after.map(screenText))
        if let tapRead, let after, readsTheSame(tapRead.elements, after.elements) {
            report.unchangedTap = tapRead.label
        }
        return report
    }

    /// Run one step on `executor` behind the checks every step of a run
    /// passes: a paused session freed first, so the checks judge the live screen
    /// the step acts on, then driving mode, then the blocked-app check. The
    /// actions a condition, repeat or measure runs pass the same checks.
    static func runStep(
        _ step: SkillStep, index: Int, executor: StepExecutor, policy: PermissionPolicy
    ) -> StepResult {
        executor.actionGuard = { action in
            accessStop(action, policy: policy)
                ?? executor.pauseStop(before: action)
                ?? drivingStop(action, executor: executor, policy: policy)
                ?? blockedTap(action, executor: executor, policy: policy)
        }
        return accessStop(step, policy: policy)
            ?? executor.pauseStop(before: step)
            ?? drivingStop(step, executor: executor, policy: policy)
            ?? blockedTap(step, executor: executor, policy: policy)
            ?? executor.execute(step: step, stepIndex: index, skillName: runName)
    }

    /// What the reply says when the screen read the same before and after a
    /// tap on `tapped` (a quoted label, or "the point (x, y)").
    static func unchangedNotice(tapped: String) -> String {
        "The screen read the same before and after tapping \(tapped). If the tap should "
            + "change it, describe the screen again; if it still has not changed, the tap did "
            + "not reach the iPhone."
    }

    /// How a point tap is named in a reply.
    static func pointName(_ point: (x: Double, y: Double)) -> String {
        "the point (\(ScreenshotGeometry.whole(point.x)), \(ScreenshotGeometry.whole(point.y)))"
    }

    /// Whether two reads show the same screen: the same structural text, with
    /// the clock, counters and badges left out (`StructuralFingerprint`), so a
    /// status bar that ticked or OCR that read a glyph differently does not
    /// hide a tap the screen did not answer.
    static func readsTheSame(_ before: [TapPoint], _ after: [TapPoint]) -> Bool {
        let structural = StructuralFingerprint.extractStructural(from: before)
        return !structural.isEmpty && structural == StructuralFingerprint.extractStructural(from: after)
    }

    /// A failed result for a step the calling app may not do now. The run was checked whole before it
    /// began; the owner may have changed the app's access since.
    private static func accessStop(_ step: SkillStep, policy: PermissionPolicy) -> StepResult? {
        guard policy.callerRules != nil, let refusal = denial(for: step, policy: policy) else { return nil }
        return StepResult(step: step, status: .failed, message: refusal, durationSeconds: 0)
    }

    /// A failed result for a step driving mode refuses (`DrivingGuard`): the
    /// screen is read right before each step that sends input.
    private static func drivingStop(
        _ step: SkillStep, executor: StepExecutor, policy: PermissionPolicy
    ) -> StepResult? {
        guard let refusal = DrivingGuard.refusal(
            tools: checkedTools(of: step), policy: policy, read: { executor.describer.describe() })
        else { return nil }
        return StepResult(step: step, status: .failed, message: refusal, durationSeconds: 0)
    }

    /// A failed result for a tap or long press that lands on the icon of an
    /// app `policy` blocks, or a key or typed text whose Return would open a
    /// blocked Spotlight top hit (`BlockedAppTapGuard`); nil for any other step.
    private static func blockedTap(
        _ step: SkillStep, executor: StepExecutor, policy: PermissionPolicy
    ) -> StepResult? {
        let refusal: String?
        switch step {
        case .tap(let text), .longPress(let text, _):
            refusal = BlockedAppTapGuard.refusal(
                target: .label(text), bridge: executor.bridge, describer: executor.describer, policy: policy)
        case .pressKey(let key, _):
            refusal = BlockedAppTapGuard.returnRefusal(
                pressesReturn: BlockedAppTapGuard.pressesReturn(key: key), bridge: executor.bridge,
                describer: executor.describer, policy: policy)
        case .type(let text):
            refusal = BlockedAppTapGuard.returnRefusal(
                pressesReturn: BlockedAppTapGuard.typesReturn(text), bridge: executor.bridge,
                describer: executor.describer, policy: policy)
        default: return nil
        }
        guard let refusal else { return nil }
        return StepResult(step: step, status: .failed, message: refusal, durationSeconds: 0)
    }

    /// The text a read shows. Unlabeled icons carry a placeholder name, not
    /// text the screen shows, so they are left out.
    static func screenText(_ result: ScreenDescriber.DescribeResult) -> String {
        ScenarioStepFormatter.screenText(
            elements: result.elements.filter { $0.text != CoreMLElementDetector.iconLabel })
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The executor for a run on `ctx`: the target's own input and OCR, with
    /// failure screenshots kept out of the server's working directory. Steps
    /// find their text through `describer`, the target's own by default.
    static func executor(
        for ctx: TargetContext, registry: TargetRegistry, call: MCPCallControl = MCPCallControl(),
        describer: (any ScreenDescribing)? = nil
    ) -> StepExecutor {
        let defaults = StepExecutorConfig.default
        let config = StepExecutorConfig(
            waitForTimeoutSeconds: defaults.waitForTimeoutSeconds,
            settlingDelayMs: defaults.settlingDelayMs,
            screenshotDir: (NSTemporaryDirectory() as NSString).appendingPathComponent(runName),
            dryRun: false)
        // Recorded so a final text tap can be compared with the read it was found in.
        let executor = StepExecutor(bridge: ctx.bridge, input: ctx.input,
                                    describer: RecordingDescriber(wrapping: describer ?? ctx.describer), capture: ctx.capture,
                                    config: config, registry: registry,
                                    ocrDescriber: ctx.ocrDescriber, profile: ctx.profile)
        executor.call = call
        return executor
    }

    /// The name failure screenshots are filed under.
    static let runName = "run_steps"

    /// Why `policy` refuses `step`, or nil when it may run. A tool that does on
    /// its own what a step does (`measure`, `reset_app`) asks the same question.
    static func denial(for step: SkillStep, policy: PermissionPolicy) -> String? {
        for tool in checkedTools(of: step) {
            if case .denied(let reason) = policy.checkTool(tool) { return reason }
        }
        switch step {
        case .launch(let app), .resetApp(let app):
            if case .denied(let reason) = policy.checkAppLaunch(app) { return reason }
        case .openURL(let url):
            if case .denied(let reason) = policy.checkAppLaunch(InputSimulation.openURLAppName) { return reason }
            if case .denied(let reason) = policy.checkURLOpen(url) { return reason }
        case .setNetwork:
            if case .denied(let reason) = policy.checkOwnerRules(app: NetworkToggle.settingsAppName) { return reason }
        case .measure(_, let action, _, _), .condition(_, let action), .repeatUntil(_, _, let action),
             .expectChange(let action):
            return denial(for: action, policy: policy)
        case .tap, .type, .clearField, .pressKey, .swipe, .waitFor, .assertVisible, .assertNotVisible,
             .screenshot, .home, .shake, .scrollTo, .longPress, .drag, .switchTarget, .scene,
             .skipped, .invalid:
            break
        }
        return nil
    }

    /// The MCP tools a step is checked as, by the policy, the owner's pause and
    /// driving mode: `toolName(of:)`, and `press_key` too for a shortcut sent
    /// with another modifier, as the same key press is on its own.
    static func checkedTools(of step: SkillStep) -> [String] {
        switch step {
        case .pressKey(let key, let modifiers):
            return MirroringShortcutKeys.pressKeyTools(key: key, modifiers: modifiers)
        case .condition(_, let action), .repeatUntil(_, _, let action), .expectChange(let action):
            return checkedTools(of: action)
        default:
            return [toolName(of: step)]
        }
    }

    /// The MCP tool whose permission a step needs: the tool that does the same
    /// thing when the agent calls it on its own.
    static func toolName(of step: SkillStep) -> String {
        switch step {
        case .launch: return "launch_app"
        case .tap: return "tap"
        case .type, .clearField: return "type_text"
        case .pressKey(let key, let modifiers):
            // Cmd+1/2/3 is Home, App Switcher or Spotlight, and needs that tool.
            return MirroringShortcutKeys.equivalentTool(key: key, modifiers: modifiers) ?? "press_key"
        case .swipe: return "swipe"
        case .waitFor, .assertVisible, .assertNotVisible: return "describe_screen"
        case .screenshot: return "screenshot"
        case .home: return "press_home"
        case .openURL: return "open_url"
        case .shake: return "shake"
        case .scrollTo: return "scroll_to"
        case .resetApp: return "reset_app"
        case .setNetwork: return "set_network"
        case .measure: return "measure"
        case .longPress: return "long_press"
        case .drag: return "drag"
        case .switchTarget: return "switch_target"
        // Reading the screen is always allowed; the action is what needs permission.
        case .condition(_, let action), .repeatUntil(_, _, let action), .expectChange(let action):
            return toolName(of: action)
        case .scene, .skipped, .invalid: return "run_steps"
        }
    }
}
