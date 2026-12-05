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
    /// The tools of steps that only read the screen or touch no device: they
    /// leave a paused session as it is, since the pause can be someone using the
    /// phone. Every other step is about to act on the device anyway.
    static let readOnlyStepTools: Set<String> = [
        "describe_screen", "screenshot", "switch_target", "run_steps",
    ]

    /// Whether `step` frees a paused session before it runs.
    static func freesPause(_ step: SkillStep) -> Bool {
        !readOnlyStepTools.contains(InlineStepRunner.toolName(of: step))
    }

    /// Free a paused session before `step` reads the screen for its target, so
    /// the target is found on the live screen rather than on the pause overlay,
    /// where the input would be refused once the session is back. Nil when the
    /// session was not paused or is connected again, else why the step cannot
    /// run (what the window asks of the user, or that it stayed paused).
    func pauseRefusal(before step: SkillStep) -> String? {
        guard Self.freesPause(step), bridge.getState() == .paused else { return nil }
        let tag = InlineStepRunner.toolName(of: step)
        DebugLog.log(tag, "step found the session paused; freeing it before reading the screen")
        return input.ensureConnected(tag: tag)
    }
}
