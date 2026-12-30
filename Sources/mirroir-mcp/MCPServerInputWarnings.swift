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
// ABOUTME: The warnings an input tool's reply ends with: a grant its events needed, and a permissions.json that does not read.
// ABOUTME: Both are things only the owner can fix, and neither shows in the tool's own result.

import HelperLib

extension MCPServer {

    /// The events posted to the HID event tap so far; 0 while grants are not checked.
    var hidPosts: Int { inputGrants.withLock { $0 }?.hidPosts() ?? 0 }

    /// The warnings for a call to `tool`. Nothing for a tool that sends no input.
    ///
    /// - Parameter hidPostsBefore: `hidPosts` as the call began.
    func inputWarnings(tool: String, hidPostsBefore: Int) -> [MCPContent] {
        guard DrivingGuard.sendsInput(tool) || DrivingGuard.stepByStepTools.contains(tool) else { return [] }
        let grants = inputGrants.withLock { $0 }.map {
            InputGrantCheck.needed($0.grants(), postedToHID: $0.hidPosts() > hidPostsBefore)
        }
        return [grants.flatMap(InputGrantCheck.warning), policy.fileWarning].compactMap { $0 }.map { .text($0) }
    }
}
