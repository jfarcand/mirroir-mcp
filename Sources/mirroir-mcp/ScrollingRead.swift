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
// ABOUTME: A read that scrolls sends swipes, so it is checked as a swipe: permission, owner pause, driving mode.
// ABOUTME: Also bounds how many swipes one scrolling call may send.

import Foundation
import HelperLib

/// `describe_screen` and `calibrate_component` only read the screen, unless
/// asked to `scroll`: then they swipe through the page, the input `swipe` and
/// `scroll_to` send. Such a call is judged as that input, so a caller with no
/// input permission, a paused session or a navigation screen cannot be
/// scrolled through a reading tool.
enum ScrollingRead {

    /// The tools that read, and swipe when their `scroll` argument is true.
    static let tools: Set<String> = ["describe_screen", "calibrate_component"]

    /// The argument that makes those tools swipe.
    static let scrollArgument = "scroll"

    /// The tool whose permission, pause and driving checks a scrolling read passes.
    static let inputTool = "swipe"

    /// The most swipes one scrolling call may send.
    static let maxScrolls = 50

    /// The tools a call to `tool` with `arguments` is checked as: a scrolling
    /// read is the read it is and the `swipe` it sends, so a read the owner
    /// denied stays denied; any other call is `tool` alone.
    static func checkedTools(_ tool: String, arguments: [String: JSONValue]) -> [String] {
        guard tools.contains(tool), arguments[scrollArgument]?.asBool() == true else { return [tool] }
        return [tool, inputTool]
    }

    /// The swipes a call may send given its `max_scrolls` (the default when
    /// absent), or why the value is refused.
    static func scrolls(_ requested: Int?) -> Result<Int, ScrollingReadRefusal> {
        let value = requested ?? EnvConfig.defaultScrollMaxAttempts
        guard value >= 1, value <= maxScrolls else {
            return .failure(ScrollingReadRefusal(message:
                "max_scrolls must be between 1 and \(maxScrolls), got \(value)"))
        }
        return .success(value)
    }
}

/// Why a scrolling call's swipe count was refused.
struct ScrollingReadRefusal: Error, Equatable {
    let message: String
}
