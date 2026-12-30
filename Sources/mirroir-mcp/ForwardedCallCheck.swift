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
// ABOUTME: The checks this Mac makes on a tool call before forwarding it to a remote target: the ones that need no screen.
// ABOUTME: Apps, URLs and each run_steps step are judged here as for a local phone; screen-reading guards stay the remote's.

import Foundation
import HelperLib

/// What this Mac's policy says about a call's arguments before the call goes
/// to another Mac's serve. `MCPServer` has already asked about the tool's
/// name; this asks what the tool's own handler would ask next and can answer
/// without the phone's screen: which app a call opens, which URL, and which
/// tools the steps of a `run_steps` are. Guards that read the screen (a tap
/// on a blocked app's icon, driving mode's navigation check) cannot run
/// here: the screen is the remote's, and so are those checks. So is
/// `set_network`'s: whether it opens Settings depends on that phone's screen.
enum ForwardedCallCheck {

    /// Why this Mac's `policy` refuses to forward `tool` with `arguments`,
    /// or nil when it may go. Arguments this Mac cannot read are left to the
    /// remote, which answers them as its own handler does.
    static func denial(tool: String, arguments: [String: JSONValue], policy: PermissionPolicy) -> String? {
        switch tool {
        case "launch_app":
            return arguments["name"]?.asString().flatMap {
                AskedLaunch.refusal(for: [.launch(appName: $0)], policy: policy)
                    ?? InlineStepRunner.denial(for: .launch(appName: $0), policy: policy)
            }
        case "reset_app":
            return arguments["name"]?.asString().flatMap {
                InlineStepRunner.denial(for: .resetApp(appName: $0), policy: policy)
            }
        case "open_url":
            return arguments["url"]?.asString().flatMap {
                InlineStepRunner.denial(for: .openURL(url: $0), policy: policy)
            }
        case "measure":
            guard let action = arguments["action"]?.asString(),
                  case .success(let parsed) = MirroirMCP.MeasureAction.parse(action) else { return nil }
            return InlineStepRunner.denial(for: parsed.step, policy: policy)
        case "generate_skill":
            guard arguments["action"]?.asString() == "explore",
                  let app = arguments["app_name"]?.asString() else { return nil }
            return MirroirMCP.exploreDenial(appName: app, policy: policy)
        case "run_steps":
            guard case .array(let values) = arguments["steps"] else { return nil }
            let raw = values.compactMap { $0.asString() }
            return AskedLaunch.refusal(for: raw.compactMap(SkillParser.parseStep), policy: policy)
                ?? InlineStepRunner.firstDenial(in: raw, policy: policy)?.message
        default:
            return nil
        }
    }
}
