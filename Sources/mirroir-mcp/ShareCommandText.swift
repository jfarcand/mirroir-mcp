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
// ABOUTME: What `mirroir-mcp share` prints: a new link, and the list of the people the iPhone is shared with.
// ABOUTME: Pure. A link is printed once, by the command that made it.

import Foundation
import HelperLib

enum ShareCommandText {

    private static let stateWidth = 18

    static func link(to name: String, url: String, until end: Date, replacesBrowser: Bool, _ clock: SharingText.Clock) -> String {
        let quoted = ShareAdmitPrompt.quoted(name)
        let replaces = replacesBrowser
            ? "\nOnce it is used, the browser \(name) uses now is disconnected." : ""
        let linkEnd = ShareRules.linkEnd(from: clock.now, shareEnd: end)
        return """
            \(name) can watch until \(clock.text(end)). This is their private link, shown this once:

                \(url)

            Send it, then call \(name) and run `mirroir-mcp share admit \(quoted)`. Ask \(name) to open the link and press Continue.
            The link alone lets nobody in. It works for one browser, and \(name) must use it before \(clock.text(linkEnd)).\(replaces)
            \(SharingText.whatTheySee)
            """
    }

    /// Said when a command names somebody in a list that cannot be read.
    static let notDone = "Nothing was done: the list of shares cannot be read. Nobody can watch now, but they could again "
        + "if the file is repaired. `mirroir-mcp share stop` ends every share."

    static func list(_ list: SharingList, _ clock: SharingText.Clock) -> String {
        if list.isUnreadable {
            return "The list of shares could not be read, so nobody can watch. "
                + "Run `mirroir-mcp share stop` to remove it, then share again."
        }
        guard !list.shares.isEmpty else { return "The iPhone is shared with nobody." }
        let nameWidth = (list.shares.map(\.name.count).max() ?? 0) + 2
        var lines = [SharingText.watching(list), ""]
        for share in list.shares {
            let since = SharingText.since(share, clock).map { $0 + ", " } ?? ""
            var until = "until " + clock.text(share.endsAt)
            if case .endNotSaved = share.state { until = "was " + until }
            lines.append(pad(share.name, nameWidth) + pad(SharingText.state(share), stateWidth) + since + until
                + (share.figures.visits == 0 ? "" : ", page open for \(SharingText.span(share.figures.seconds)), "
                    + SharingText.count(share.figures.visits, "visit", "visits")))
            lines += SharingText.warnings(share, clock).map { String(repeating: " ", count: nameWidth) + $0 }
        }
        return (lines + ["", SharingText.whatTheySee]).joined(separator: "\n")
    }

    private static func pad(_ text: String, _ width: Int) -> String {
        text + String(repeating: " ", count: max(2, width - text.count))
    }
}
