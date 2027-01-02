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
// ABOUTME: Terminal-boundary protocols: the full-screen display `mirroir-mcp relay` draws its state on and reads keys from.
// ABOUTME: The linked Rust library implements it; tests script it. Also the actions and errors that cross that boundary.

import Foundation

// MARK: - Relay console display

/// Which value a copy action asks for, by the `index` the C ABI gives it.
enum RelayConsoleCopyTarget: UInt32, Equatable, Sendable {
    /// The pairing code on the Pair screen.
    case code = 0
    /// The connector address (`mcp_url`).
    case mcpURL = 1
    /// The private link on a guests screen.
    case link = 2
}

/// A key of the guests screens, whose meaning is Swift's.
enum RelayConsoleKey: Equatable, Sendable {
    case character(Character)
    case up, down, enter, escape, backspace

    /// The key the C ABI's `index` stands for; nil for one this build does not know.
    init?(index: UInt32) {
        switch index {
        case 0x110000: self = .up
        case 0x110001: self = .down
        case 0x110002: self = .enter
        case 0x110003: self = .escape
        case 0x110004: self = .backspace
        default:
            guard let scalar = Unicode.Scalar(index) else { return nil }
            self = .character(Character(scalar))
        }
    }
}

/// What a key press on the display means. Row numbers count from 0 in the list of the last
/// snapshot drawn: `checks` for `openFix`, `pending` for `refuse`, `allowed` for `remove`.
enum RelayConsoleAction: Equatable, Sendable {
    /// No key before the timeout, a resize, or a key that means nothing on that screen.
    case none
    /// Esc, q or Ctrl-C.
    case quit
    /// `r`: run the checks again.
    case recheck
    /// `o`: open the fix of the check in this row.
    case openFix(row: Int)
    /// Enter on Pair: open the pairing page.
    case openPairPage
    /// `y` on Confirm: the account is the person's own.
    case confirmYes
    /// `n`, Enter, Esc or q on Confirm: it is not.
    case confirmNo
    /// `a` on Terms.
    case acceptTerms
    /// `t` on Terms.
    case openTerms
    /// `x` on the panel: refuse the request in this row.
    case refuse(row: Int)
    /// `d` on the panel: remove the access of the client in this row.
    case remove(row: Int)
    /// `c`: copy a value on this Mac.
    case copy(RelayConsoleCopyTarget)
    /// A key of the guests screens, or `g` on the panel.
    case key(RelayConsoleKey)
    /// The terminal failed while waiting for a key, with this error code; it is already restored.
    case failed(code: Int32)

    /// The action the C ABI's `(kind, index)` pair stands for. A kind this build does not know,
    /// or a copy target it does not know, means nothing: `.none`.
    init(kind: UInt32, index: UInt32) {
        let row = Int(index)
        switch kind {
        case 1: self = .quit
        case 2: self = .recheck
        case 3: self = .openFix(row: row)
        case 4: self = .openPairPage
        case 5: self = .confirmYes
        case 6: self = .confirmNo
        case 7: self = .acceptTerms
        case 8: self = .openTerms
        case 9: self = .refuse(row: row)
        case 10: self = .remove(row: row)
        case 11: self = RelayConsoleCopyTarget(rawValue: index).map { .copy($0) } ?? .none
        case 12: self = .failed(code: Int32(clamping: index))
        case 13: self = RelayConsoleKey(index: index).map { .key($0) } ?? .none
        default: self = .none
        }
    }
}

/// Why the display refused a call, by the stable codes of the C ABI.
enum RelayConsoleDisplayError: LocalizedError, Equatable {
    /// Standard input or output is not a terminal.
    case notATerminal
    /// `TERM` is unset or `dumb`.
    case dumbTerminal
    /// The terminal refused an operation; the display is closed and the terminal restored.
    case terminal(String)
    /// A snapshot the display could not read: a field Swift and the library disagree on.
    case refusedState(String)
    /// No display is open.
    case notOpen
    /// A display is already open.
    case alreadyOpen
    /// The linked library speaks another version of the C ABI.
    case abiMismatch(linked: UInt32, expected: UInt32)
    /// A code this build does not know, with the library's message for it.
    case unknown(code: Int32, message: String)

    /// The C ABI's codes, as `crates/mirroir-relay-tui/src/error.rs` defines them.
    static let notATerminalCode: Int32 = 1
    static let dumbTerminalCode: Int32 = 2
    static let terminalCode: Int32 = 3
    static let nullStateCode: Int32 = 4
    static let badStateCode: Int32 = 5
    static let notOpenCode: Int32 = 6
    static let alreadyOpenCode: Int32 = 7

    /// The error of a non-zero code the C ABI returned, with the library's message for it.
    init(code: Int32, message: String) {
        switch code {
        case Self.notATerminalCode: self = .notATerminal
        case Self.dumbTerminalCode: self = .dumbTerminal
        case Self.terminalCode: self = .terminal(message)
        case Self.nullStateCode, Self.badStateCode: self = .refusedState(message)
        case Self.notOpenCode: self = .notOpen
        case Self.alreadyOpenCode: self = .alreadyOpen
        default: self = .unknown(code: code, message: message)
        }
    }

    /// Whether the display closed itself and restored the terminal: only a terminal failure does.
    var endsDisplay: Bool {
        if case .terminal = self { return true }
        return false
    }

    var errorDescription: String? {
        switch self {
        case .notATerminal: return "Standard input or output is not a terminal."
        case .dumbTerminal: return "TERM is unset or dumb."
        case .terminal(let message): return "The terminal failed: \(message)."
        case .refusedState(let message): return "The screen refused its state: \(message)."
        case .notOpen: return "The terminal app is not open."
        case .alreadyOpen: return "The terminal app is already open."
        case .abiMismatch(let linked, let expected):
            return "The linked terminal app speaks ABI \(linked); this build expects \(expected)."
        case .unknown(let code, let message): return "The terminal app failed (code \(code)): \(message)."
        }
    }
}

/// The full-screen terminal display of `mirroir-mcp relay`. Boundary: the terminal, through the
/// linked Rust library. Swift owns the loop: it draws a JSON snapshot, then waits for the next
/// action. Every call but `restore` is made from the one thread that runs the loop.
protocol RelayConsoleDisplaying: AnyObject, Sendable {
    /// Take over the terminal: raw mode and the alternate screen.
    ///
    /// - Throws: `RelayConsoleDisplayError`; the terminal is left as it was.
    func open() throws
    /// Draw a snapshot, the JSON object `crates/mirroir-relay-tui/src/state.rs` reads.
    ///
    /// - Throws: `RelayConsoleDisplayError.refusedState` for a snapshot it cannot read (the
    ///   last frame stays), `.terminal` when the terminal failed (the display is closed).
    func draw(_ stateJSON: String) throws
    /// Wait up to `timeout` seconds for a key, and say what it means; `.none` on timeout.
    func nextAction(timeout: TimeInterval) -> RelayConsoleAction
    /// Give the terminal back: leave the alternate screen and raw mode.
    func close()
    /// Give the terminal back from any thread, such as the signal queue, while the loop's
    /// thread may be waiting in `nextAction`. Idempotent.
    func restore()
}
