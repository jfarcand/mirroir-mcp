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
// ABOUTME: Copies on the iPhone (Cmd+A optional, then Cmd+C) and waits for Universal Clipboard to bring the text.
// ABOUTME: Returns only text the phone sent after the copy, never what the Mac's clipboard already held.

import Foundation

/// Reads exact text off the phone through its clipboard, for values OCR
/// misreads (codes, URLs, long text). The copy reaches the Mac through
/// Universal Clipboard, about one second after Cmd+C on an iPhone XR
/// (measured 2026-11-28).
enum ClipboardReader {

    /// The pause between two looks at the Mac's pasteboard.
    static let pollUs: useconds_t = 200_000

    /// Why no text was read.
    struct Failure: Error, Equatable {
        let message: String
    }

    /// Copy on the phone and wait at most `timeoutSeconds` for the copy to
    /// reach the Mac. With `selectAll`, Cmd+A selects the focused field (or
    /// the page) first; otherwise the phone's current selection is copied.
    ///
    /// Succeeds only with text that arrived after the copy and that
    /// Universal Clipboard marks as sent by another device: a change made on
    /// this Mac meanwhile is passed over, and the Mac's previous contents are
    /// never returned.
    static func read(
        selectAll: Bool, timeoutSeconds: Int,
        input: any InputProviding, pasteboard: any PasteboardAccessing,
        isCancelled: () -> Bool,
        clock: () -> CFAbsoluteTime = { CFAbsoluteTimeGetCurrent() },
        pause: (useconds_t) -> Void = { usleep($0) }
    ) -> Result<String, Failure> {
        var seen = pasteboard.changeCount
        if selectAll, let failure = press("a", input: input) { return .failure(failure) }
        if let failure = press("c", input: input) { return .failure(failure) }
        let deadline = clock() + Double(timeoutSeconds)
        var localChange = false
        repeat {
            if isCancelled() {
                return .failure(Failure(message: "The wait for the phone's copy was cancelled."))
            }
            let count = pasteboard.changeCount
            if count != seen {
                seen = count
                switch pasteboard.arrival() {
                case .remoteText(let text):
                    return .success(text)
                case .remoteWithoutText:
                    return .failure(Failure(message:
                        "The phone's copy reached the Mac with no text in it (an image or a file?)."))
                case .local:
                    localChange = true
                }
            }
            guard clock() < deadline else { break }
            pause(pollUs)
        } while true
        let local = localChange
            ? " The Mac's clipboard changed meanwhile, but from a copy made on this Mac, not the phone."
            : ""
        return .failure(Failure(message:
            "Nothing arrived from the phone within \(timeoutSeconds)s.\(local) Either nothing was "
            + "selected on the phone (give select_all: true to copy a focused field), or "
            + "Universal Clipboard is off: it needs Handoff on the iPhone and on this Mac, "
            + "the same Apple Account, and Bluetooth and Wi-Fi on."))
    }

    /// Press Command with `key`; the failure that says it was not sent, or nil.
    private static func press(_ key: String, input: any InputProviding) -> Failure? {
        let result = input.pressKey(keyName: key, modifiers: ["command"])
        guard !result.success else { return nil }
        return Failure(message: "Command-\(key.uppercased()) was not sent: "
            + (result.error ?? "no reason given"))
    }
}
