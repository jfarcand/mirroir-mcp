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
// ABOUTME: Shows a macOS notification through osascript, which a process with no app bundle can use.
// ABOUTME: The title and the message travel as arguments of the script, never inside its text.

import Foundation

/// Posts notifications with `/usr/bin/osascript`, which macOS shows as Script Editor's.
struct OsascriptNotifier: UserNotifying {
    /// The program that runs the script.
    static let osascript = URL(fileURLWithPath: "/usr/bin/osascript")
    /// Longest the script may take before it is stopped.
    static let timeoutSeconds = 5

    func notify(title: String, message: String) -> Bool {
        let outcome = ChildProcess.run(executable: Self.osascript, arguments: Self.arguments(title: title, message: message),
                                       timeoutSeconds: Self.timeoutSeconds)
        if case .exited(status: 0, _, _) = outcome { return true }
        DebugLog.persist("notify", "a notification could not be shown: \(outcome)")
        return false
    }

    /// The arguments of osascript for a notification: a fixed script that reads the message
    /// and the title from its argument list, so no text of theirs is ever run as script.
    static func arguments(title: String, message: String) -> [String] {
        ["-e", "on run argv", "-e", "display notification (item 1 of argv) with title (item 2 of argv)",
         "-e", "end run", message, title]
    }
}
