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
// ABOUTME: What holds every input to the phone back: the owner's pause, or a question to the owner on the Mac's screen.
// ABOUTME: Asked before each call, each step and each action, in every mirroir process, since both are files.

import HelperLib

/// The two holds, asked together. The pause is said first: it outlasts a question.
enum InputHold {

    /// Why a call checked as each of `tools` is refused now, or nil.
    static func refusal(tools: [String], arguments: [String: JSONValue] = [:],
                        pause: OwnerPause.State? = OwnerPause.current(),
                        asking: @autoclosure () -> Bool = OpenQuestion.isOpen()) -> String? {
        if let paused = OwnerPause.refusal(tools: tools, arguments: arguments, state: pause) { return paused }
        // The pause's own rule says which tools a hold stops; a finger is always lifted.
        guard OwnerPause.refusal(tools: tools, arguments: arguments,
                                 state: OwnerPause.State(since: "", reason: nil)) != nil, asking() else { return nil }
        return "The phone's owner is answering a question on the Mac, so no input was sent: it could land on "
            + "that question. Screen reads still work. Retry once it is answered, within "
            + "\(AppApprovals.answerSeconds) seconds."
    }
}
