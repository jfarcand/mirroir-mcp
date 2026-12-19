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
// ABOUTME: The relay terminal app's display: the linked Rust library behind RelayConsoleDisplaying.
// ABOUTME: Compiled only when Package.swift found the library (RELAY_TUI); RelayConsoleDisplay.make() picks it.

import Foundation

#if RELAY_TUI
import CMirroirRelayTUI

/// The full-screen display of `mirroir-mcp relay`, drawn by `libmirroir_relay_tui.a`.
///
/// No Rust-allocated memory crosses the boundary: a snapshot goes in for the length of a call,
/// and messages come back as static strings, so nothing is freed. Every call but `restore` is
/// made from the loop's thread; `restore` takes no session lock in the library.
final class RelayTUIDisplay: RelayConsoleDisplaying, @unchecked Sendable {

    /// The ABI version this binding speaks (`ABI_VERSION` in `crates/mirroir-relay-tui/src/ffi.rs`).
    static let expectedABIVersion: UInt32 = MIRROIR_RELAY_TUI_ABI_VERSION

    /// Milliseconds in a second, for `next_action`'s timeout.
    private static let millisecondsPerSecond: TimeInterval = 1000

    func open() throws {
        let linked = mirroir_relay_tui_abi_version()
        guard linked == Self.expectedABIVersion else {
            throw RelayConsoleDisplayError.abiMismatch(linked: linked, expected: Self.expectedABIVersion)
        }
        try Self.check(mirroir_relay_tui_open(0))
    }

    func draw(_ stateJSON: String) throws {
        guard !stateJSON.utf8.contains(0) else {
            throw RelayConsoleDisplayError.refusedState("the snapshot holds a NUL byte")
        }
        try Self.check(stateJSON.withCString { mirroir_relay_tui_draw($0) })
    }

    func nextAction(timeout: TimeInterval) -> RelayConsoleAction {
        let clamped = min(max(timeout, 0) * Self.millisecondsPerSecond, TimeInterval(UInt32.max))
        let raw = mirroir_relay_tui_next_action(UInt32(clamped))
        return RelayConsoleAction(kind: raw.kind, index: raw.index)
    }

    func close() {
        _ = mirroir_relay_tui_close()
    }

    func restore() {
        mirroir_relay_tui_restore()
    }

    /// The library's own text for a status code.
    static func message(code: Int32) -> String {
        guard let pointer = mirroir_relay_tui_error_message(code) else {
            return "relay terminal app status \(code)"
        }
        return String(cString: pointer)
    }

    private static func check(_ code: Int32) throws {
        guard code != MIRROIR_RELAY_TUI_OK else { return }
        throw RelayConsoleDisplayError(code: code, message: message(code: code))
    }
}
#endif
