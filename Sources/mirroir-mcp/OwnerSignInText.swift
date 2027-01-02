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
// ABOUTME: What the terminal says of a browser that asks to sign in as the owner, and of one that is signed in.
// ABOUTME: Pure. Its words differ from an application's request and from a guest's, whose codes do other things.

import Foundation
import HelperLib

enum OwnerSignInText {

    /// The browsers that ask, each with the code that signs it in.
    static func listing(_ waiting: [ShownSignIn]) -> String {
        let (who, verb) = waiting.count == 1 ? ("A browser", "asks") : ("\(waiting.count) browsers", "ask")
        let rows = waiting.map { """

              Browser      \(printable($0.waiting.browser)), as reported
              Address      \(printable($0.waiting.address)), as reported by the relay
              Code         \($0.code)

            """ }
        return "\n\(who) \(verb) to sign in as you, to see and end sharing.\n" + rows.joined() + """

            If that is you, just now, type the code on that page. Another address, or not you? Type \(ApprovalPrompt.refusal) here.
            Never give this code to anyone, a guest included.
            """
    }

    static func done(_ browser: SignedInBrowser) -> String {
        "Signed in as you: \(printable(browser.label)). `mirroir-mcp auth list` shows the browsers signed in."
    }

    /// One line of `auth list`: id, browser, signed in, last used, lapses.
    static func line(_ browser: SignedInBrowser) -> String {
        let formatter = ISO8601DateFormatter()
        return [browser.id.uuidString.lowercased(), printable(browser.label),
                "signed in " + formatter.string(from: browser.signedInAt),
                "used " + formatter.string(from: browser.lastUsedAt),
                "lapses " + formatter.string(from: browser.lapsesAt),
                "may do: see and end sharing"].joined(separator: "  ")
    }

    private static func printable(_ text: String) -> String {
        TerminalText.clean(text, max: TimingConstants.oauthApprovalMaxFieldCharacters)
    }
}
