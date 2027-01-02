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
// ABOUTME: Tests of RelayTUIDisplay, the linked library behind RelayConsoleDisplaying, against the C header.
// ABOUTME: Without the library (no RELAY_TUI) they check that the console gets no display and prints the steps.

import Foundation
import XCTest
@testable import mirroir_mcp

#if RELAY_TUI
import CMirroirRelayTUI

final class RelayTUIDisplayTests: XCTestCase {

    private let display = RelayTUIDisplay()

    override func tearDown() {
        display.close()
        super.tearDown()
    }

    func testTheLinkedLibrarySpeaksThisBindingsABI() {
        XCTAssertEqual(mirroir_relay_tui_abi_version(), RelayTUIDisplay.expectedABIVersion)
        XCTAssertNotNil(RelayConsoleDisplay.make())
    }

    func testEveryHeaderKindDecodesToItsAction() {
        let expected: [(UInt32, UInt32, RelayConsoleAction)] = [
            (MIRROIR_RELAY_TUI_KIND_NONE, 0, .none),
            (MIRROIR_RELAY_TUI_KIND_QUIT, 0, .quit),
            (MIRROIR_RELAY_TUI_KIND_RECHECK, 0, .recheck),
            (MIRROIR_RELAY_TUI_KIND_OPEN_FIX, 2, .openFix(row: 2)),
            (MIRROIR_RELAY_TUI_KIND_OPEN_PAIR_PAGE, 0, .openPairPage),
            (MIRROIR_RELAY_TUI_KIND_CONFIRM_YES, 0, .confirmYes),
            (MIRROIR_RELAY_TUI_KIND_CONFIRM_NO, 0, .confirmNo),
            (MIRROIR_RELAY_TUI_KIND_ACCEPT_TERMS, 0, .acceptTerms),
            (MIRROIR_RELAY_TUI_KIND_OPEN_TERMS, 0, .openTerms),
            (MIRROIR_RELAY_TUI_KIND_REFUSE, 1, .refuse(row: 1)),
            (MIRROIR_RELAY_TUI_KIND_REMOVE, 3, .remove(row: 3)),
            (MIRROIR_RELAY_TUI_KIND_COPY, MIRROIR_RELAY_TUI_COPY_CODE, .copy(.code)),
            (MIRROIR_RELAY_TUI_KIND_COPY, MIRROIR_RELAY_TUI_COPY_MCP_URL, .copy(.mcpURL)),
            (MIRROIR_RELAY_TUI_KIND_COPY, MIRROIR_RELAY_TUI_COPY_LINK, .copy(.link)),
            (MIRROIR_RELAY_TUI_KIND_KEY, 0x78, .key(.character("x"))),
            (MIRROIR_RELAY_TUI_KIND_KEY, MIRROIR_RELAY_TUI_KEY_UP, .key(.up)),
            (MIRROIR_RELAY_TUI_KIND_KEY, MIRROIR_RELAY_TUI_KEY_DOWN, .key(.down)),
            (MIRROIR_RELAY_TUI_KIND_KEY, MIRROIR_RELAY_TUI_KEY_ENTER, .key(.enter)),
            (MIRROIR_RELAY_TUI_KIND_KEY, MIRROIR_RELAY_TUI_KEY_ESC, .key(.escape)),
            (MIRROIR_RELAY_TUI_KIND_KEY, MIRROIR_RELAY_TUI_KEY_BACKSPACE, .key(.backspace)),
            (MIRROIR_RELAY_TUI_KIND_FAILED, UInt32(MIRROIR_RELAY_TUI_NOT_OPEN), .failed(code: MIRROIR_RELAY_TUI_NOT_OPEN)),
        ]
        for (kind, index, action) in expected {
            XCTAssertEqual(RelayConsoleAction(kind: kind, index: index), action, "kind \(kind)")
        }
    }

    func testEveryHeaderStatusMapsToItsError() {
        XCTAssertEqual(RelayConsoleDisplayError.notATerminalCode, MIRROIR_RELAY_TUI_NOT_A_TERMINAL)
        XCTAssertEqual(RelayConsoleDisplayError.dumbTerminalCode, MIRROIR_RELAY_TUI_DUMB_TERMINAL)
        XCTAssertEqual(RelayConsoleDisplayError.terminalCode, MIRROIR_RELAY_TUI_TERMINAL_ERROR)
        XCTAssertEqual(RelayConsoleDisplayError.nullStateCode, MIRROIR_RELAY_TUI_NULL_STATE)
        XCTAssertEqual(RelayConsoleDisplayError.badStateCode, MIRROIR_RELAY_TUI_BAD_STATE)
        XCTAssertEqual(RelayConsoleDisplayError.notOpenCode, MIRROIR_RELAY_TUI_NOT_OPEN)
        XCTAssertEqual(RelayConsoleDisplayError.alreadyOpenCode, MIRROIR_RELAY_TUI_ALREADY_OPEN)
    }

    func testOpenWithoutATerminalIsRefused() {
        guard isatty(STDIN_FILENO) == 0 || isatty(STDOUT_FILENO) == 0 else {
            // From a real terminal open may succeed, or refuse a dumb TERM; tearDown closes it.
            do { try display.open() } catch {
                XCTAssertEqual(error as? RelayConsoleDisplayError, .dumbTerminal)
            }
            return
        }
        XCTAssertThrowsError(try display.open()) { error in
            XCTAssertEqual(error as? RelayConsoleDisplayError, .notATerminal)
        }
    }

    func testASnapshotThatIsNotJSONIsRefused() {
        XCTAssertThrowsError(try display.draw("{not json")) { error in
            guard case .refusedState = error as? RelayConsoleDisplayError else {
                return XCTFail("got \(error)")
            }
        }
    }

    func testASnapshotWithANULByteIsRefusedBeforeTheLibrary() {
        XCTAssertThrowsError(try display.draw("{\u{0}}")) { error in
            guard case .refusedState = error as? RelayConsoleDisplayError else {
                return XCTFail("got \(error)")
            }
        }
    }

    func testCallsWithoutASessionSayNotOpen() {
        guard isatty(STDIN_FILENO) == 0 || isatty(STDOUT_FILENO) == 0 else { return }
        XCTAssertThrowsError(try display.draw(#"{"screen":"checks"}"#)) { error in
            XCTAssertEqual(error as? RelayConsoleDisplayError, .notOpen)
        }
        XCTAssertEqual(display.nextAction(timeout: 0), .failed(code: MIRROIR_RELAY_TUI_NOT_OPEN))
        display.restore()
        display.restore()
    }

    func testTheLibrarysMessagesAreItsOwn() {
        XCTAssertEqual(RelayTUIDisplay.message(code: MIRROIR_RELAY_TUI_NOT_A_TERMINAL),
                       "stdin or stdout is not a terminal")
        XCTAssertFalse(RelayTUIDisplay.message(code: 99).isEmpty)
    }
}

#else

final class RelayTUIDisplayTests: XCTestCase {

    func testABuildWithoutTheLibraryHasNoDisplay() {
        XCTAssertNil(RelayConsoleDisplay.make())
        XCTAssertFalse(RelayConsoleDisplay.isLinked)
    }
}

#endif
