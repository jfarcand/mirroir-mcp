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
// ABOUTME: Frees a paused session before a step that acts on the device reads the screen for it.
// ABOUTME: A step that only reads the screen leaves the pause alone, like describe_screen does.

import Foundation
import HelperLib

extension StepExecutor {
    /// Whether `step` frees a paused session before it runs: every step that
    /// acts on the device, so it reads its target on the live screen and not on
    /// the pause overlay. A step that only reads the screen leaves the pause as
    /// it is, since the pause can be someone using the phone. So does a tap or
    /// long press given as a point: that point was read earlier, maybe on the
    /// overlay, and the pointing input refuses it once it frees the pause.
    static func freesPause(_ step: SkillStep) -> Bool {
        switch step {
        case .waitFor, .assertVisible, .assertNotVisible, .screenshot, .switchTarget,
             .skipped, .invalid:
            return false
        case .tap(let label), .longPress(let label, _):
            return TapStepPoint.parse(label) == nil
        case .condition(_, let action), .repeatUntil(_, _, let action), .expectChange(let action):
            return freesPause(action)
        case .launch, .type, .clearField, .pressKey, .swipe, .home, .openURL, .shake,
             .scrollTo, .resetApp, .setNetwork, .measure, .drag, .scene:
            return true
        }
    }

    /// Free a paused session before `step` reads the screen for it (its target,
    /// its check, or the screen a guard judges). Nil when the session was not
    /// paused or is connected again, else why the step cannot run: what the
    /// window asks of the user, or that it stayed paused. A dry run plays
    /// nothing, so it presses nothing either.
    func pauseRefusal(before step: SkillStep) -> String? {
        guard !config.dryRun, Self.freesPause(step), bridge.getState() == .paused else { return nil }
        let tag = InlineStepRunner.toolName(of: step)
        DebugLog.log(tag, "step found the session paused; freeing it before reading the screen")
        return input.ensureConnected(tag: tag)
    }

    /// `pauseRefusal(before:)` as the failed result of `step`, or nil.
    func pauseStop(before step: SkillStep) -> StepResult? {
        pauseRefusal(before: step).map {
            StepResult(step: step, status: .failed, message: $0, durationSeconds: 0)
        }
    }
}
