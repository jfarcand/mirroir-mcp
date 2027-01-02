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
// ABOUTME: What is typed on the guests screens of the terminal app, and the link one of them shows.
// ABOUTME: Values only. A link is held by the screen that shows it and goes with it.

import Foundation
import HelperLib

/// A text being typed. The first key replaces the text offered.
struct TypedText: Equatable, Sendable {
    private(set) var text: String
    private var isOffered: Bool

    init(_ offered: String = "") {
        text = offered
        isOffered = !offered.isEmpty
    }

    mutating func press(_ key: RelayConsoleKey) {
        switch key {
        case .backspace: if !text.isEmpty { text.removeLast() }
        case .character(let character):
            if isOffered { text = "" }
            guard text.count < TimingConstants.sharingMaxNameCharacters else { return }
            text += TerminalText.clean(String(character), max: 1)
        case .up, .down, .enter, .escape: return
        }
        isOffered = false
    }
}

/// Who to share with, and for how long.
struct ShareForm: Equatable, Sendable {
    var name = TypedText()
    var time = TypedText(RelayConsoleGuestsScreen.defaultTime)
    /// Whether the keys change the time, and not the name.
    var isOnTime = false
}

/// A link that was just made.
struct MadeLink: Equatable, Sendable {
    /// For the page that goes on to let them in; nil when the list could not be read just then.
    var share: ShareID?
    let name: String
    let url: String
    let endsAt: Date
    /// When the link stops letting anybody in.
    let usableUntil: Date
    /// Somebody was let in before: once this link is used, their browser is disconnected.
    let replacesBrowser: Bool
}
