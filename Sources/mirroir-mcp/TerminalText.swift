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
// ABOUTME: Makes text from another machine safe to print in a terminal: control and format characters are dropped, and it is cut short.
// ABOUTME: Pure. A name a relay supplies cannot move the cursor, start a new line or hide what follows it.

import Foundation

/// Text that came from somewhere else, made printable.
enum TerminalText {

    private static let dropped: Set<Unicode.GeneralCategory> = [
        .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned,
    ]

    /// `text` without control characters, format characters (the ones that reorder or
    /// hide text among them) and line breaks, cut to `max` characters.
    static func clean(_ text: String, max: Int) -> String {
        let kept = text.unicodeScalars.filter { !dropped.contains($0.properties.generalCategory) }
        return String(String(String.UnicodeScalarView(kept)).prefix(max))
    }
}
