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
// ABOUTME: Finds the launches of a call that wait on the owner's yes, and asks for each before anything runs.
// ABOUTME: Asked last: a call some other rule refuses is refused without a question.

import HelperLib

/// The question in front of `launch_app` and the `launch` steps of `run_steps`.
enum AskedLaunch {

    /// Why `steps` may not run, or nil: nothing in them needs the owner's yes,
    /// or they gave it. Nil too when another rule refuses a step, which the
    /// caller's own check then says.
    static func refusal(for steps: [SkillStep], policy: PermissionPolicy) -> String? {
        let apps = steps.compactMap(launchedApp).compactMap(policy.appToAskAbout)
        guard !apps.isEmpty else { return nil }
        let assumed = policy.assumingOwnerAllows()
        let refusedAnyway = steps.contains { step in
            InlineStepRunner.denial(for: step, policy: launchedApp(step) == nil ? policy : assumed) != nil
        }
        guard !refusedAnyway else { return nil }
        for app in apps where !AppApprovals.allows(app) {
            if let refusal = AppApprovals.refusal(app: app) { return refusal }
        }
        return nil
    }

    /// The app `step` launches, itself or as the action it checks or repeats.
    static func launchedApp(_ step: SkillStep) -> String? {
        switch step {
        case .launch(let app):
            return app
        case .measure(_, let action, _, _), .condition(_, let action), .repeatUntil(_, _, let action),
             .expectChange(let action):
            return launchedApp(action)
        default:
            return nil
        }
    }
}
