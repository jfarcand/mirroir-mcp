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
// ABOUTME: Where the relay terminal app's display comes from: the linked Rust library, or none in a build without it.
// ABOUTME: Also holds the display while it is open, so the signal path can give the terminal back before exiting.

import Darwin
import Foundation

/// The relay terminal app's display, and the one that is open.
enum RelayConsoleDisplay {

    /// The terminal that cannot draw a full screen.
    static let dumbTerminal = "dumb"

    /// Whether this build links the terminal app (`RELAY_TUI`, set by Package.swift when the
    /// library was built).
    static var isLinked: Bool {
        #if RELAY_TUI
        return true
        #else
        return false
        #endif
    }

    /// The display of the linked library, or nil in a build without it.
    static func make() -> (any RelayConsoleDisplaying)? {
        #if RELAY_TUI
        return RelayTUIDisplay()
        #else
        return nil
        #endif
    }

    /// Whether a full screen can be drawn here: standard input and output are terminals, and
    /// `TERM` names one that is not dumb.
    static func canDraw(environment: [String: String] = ProcessInfo.processInfo.environment,
                        isTerminal: (Int32) -> Bool = { isatty($0) == 1 }) -> Bool {
        guard isTerminal(STDIN_FILENO), isTerminal(STDOUT_FILENO) else { return false }
        guard let term = environment["TERM"], !term.isEmpty, term != dumbTerminal else { return false }
        return true
    }

    private static let slot = OpenSlot()

    /// Record `display` as open, for `restoreOpen`.
    static func opened(_ display: any RelayConsoleDisplaying) { slot.set(display) }

    /// The display was closed.
    static func closed() { slot.set(nil) }

    /// Give the terminal back if a display is open; from the signal queue or an exit handler.
    static func restoreOpen() { slot.get()?.restore() }

    /// The open display, guarded by a lock that is only ever held to read or write it.
    private final class OpenSlot: @unchecked Sendable {
        // @unchecked Sendable: `display` is guarded by `lock`.
        private let lock = NSLock()
        private var display: (any RelayConsoleDisplaying)?

        func set(_ value: (any RelayConsoleDisplaying)?) { lock.withLock { display = value } }
        func get() -> (any RelayConsoleDisplaying)? { lock.withLock { display } }
    }
}
