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
// ABOUTME: Runs one measure MCP call as the measure step run_steps runs, through the same StepExecutor.
// ABOUTME: The permission policy, the blocked-app checks, the launch confirmation and the wait are the step's own.

import Foundation
import HelperLib

/// What the `measure` tool does once its arguments are read: the `measure:`
/// step, run through `InlineStepRunner` on the target's OCR, its result as
/// the tool's reply.
enum MeasureCall {

    /// Measure `action` until `until` shows, on `ctx`, under `call`'s cancel
    /// and progress. The reply is the step's own message.
    static func run(
        _ step: SkillStep, ctx: TargetContext, registry: TargetRegistry,
        policy: PermissionPolicy, call: MCPCallControl
    ) -> MCPToolResult {
        // The action needs the permission the same step needs in run_steps,
        // and a launch must be of an app this policy lets open.
        if let denial = InlineStepRunner.denial(for: step, policy: policy) {
            return .error(denial)
        }
        // Text is found and waited for by OCR alone, never by the vision describer.
        let executor = InlineStepRunner.executor(
            for: ctx, registry: registry, call: call, describer: ctx.ocrDescriber)
        let result = InlineStepRunner.runStep(step, index: 0, executor: executor, policy: policy)
        let message = result.message ?? result.status.rawValue
        return result.status == .passed ? .text(message) : .error(message)
    }
}
