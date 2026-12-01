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
// ABOUTME: Tests the keysym table, the modifier tracker's down/up handling and the Cmd+1/2/3 phone intents.
// ABOUTME: Every named key must resolve to a key press_key accepts; unmapped keysyms are ignored, never errors.

import HelperLib
import XCTest
@testable import mirroir_mcp

final class RFBKeysymTests: XCTestCase {

    private func actions(_ events: [(UInt32, Bool)]) -> [RFBKeyAction] {
        var tracker = RFBModifierTracker()
        return events.compactMap { tracker.handle(keysym: $0.0, down: $0.1) }
    }

    func testLatin1AndUnicodeKeysymsAreCharacters() {
        XCTAssertEqual(RFBKeysym.key(for: 0x61)?.key, .character("a"))
        XCTAssertEqual(RFBKeysym.key(for: 0x41)?.key, .character("A"))
        XCTAssertEqual(RFBKeysym.key(for: 0x20)?.key, .character(" "))
        XCTAssertEqual(RFBKeysym.key(for: 0xE9)?.key, .character("é"))
        XCTAssertEqual(RFBKeysym.key(for: 0x0100_20AC)?.key, .character("€"))
        XCTAssertEqual(RFBKeysym.key(for: 0x0101_F600)?.key, .character("😀"))
        XCTAssertEqual(RFBKeysym.key(for: 0xFFB7)?.key, .character("7"))
        XCTAssertEqual(RFBKeysym.key(for: 0x20AC)?.key, .character("€"))
    }

    func testSpecialKeysMapToPressKeyNames() {
        XCTAssertEqual(RFBKeysym.key(for: 0xFF08)?.key, .named(.delete))
        XCTAssertEqual(RFBKeysym.key(for: 0xFF09)?.key, .named(.tab))
        XCTAssertEqual(RFBKeysym.key(for: 0xFF0D)?.key, .named(.return))
        XCTAssertEqual(RFBKeysym.key(for: 0xFF8D)?.key, .named(.return))
        XCTAssertEqual(RFBKeysym.key(for: 0xFF1B)?.key, .named(.escape))
        XCTAssertEqual(RFBKeysym.key(for: 0xFF51)?.key, .named(.left))
        XCTAssertEqual(RFBKeysym.key(for: 0xFF52)?.key, .named(.up))
        XCTAssertEqual(RFBKeysym.key(for: 0xFF53)?.key, .named(.right))
        XCTAssertEqual(RFBKeysym.key(for: 0xFF54)?.key, .named(.down))
        XCTAssertEqual(RFBKeysym.key(for: 0xFF50)?.impliedModifiers, [.command])
        XCTAssertEqual(RFBKeysym.key(for: 0xFE20)?.impliedModifiers, [.shift])
        for name in RFBKeysym.namedKeys.values {
            XCTAssertNotNil(AppleScriptKeyMap.keyCode(for: name), name.rawValue)
        }
    }

    func testKeysymsWithoutAnEquivalentAreIgnored() {
        for keysym: UInt32 in [0xFFFF, 0xFF63, 0xFFBE, 0xFF55, 0xFF56, 0xFFE5, 0x7F, 0x1F, 0x01A1, 0x0100_0007, 0] {
            XCTAssertNil(RFBKeysym.key(for: keysym), String(keysym, radix: 16))
            XCTAssertEqual(actions([(keysym, true), (keysym, false)]), [])
        }
    }

    func testModifierTable() {
        XCTAssertEqual(RFBKeysym.modifier(for: 0xFFE1), .shift)
        XCTAssertEqual(RFBKeysym.modifier(for: 0xFFE4), .control)
        XCTAssertEqual(RFBKeysym.modifier(for: 0xFFE9), .option)
        XCTAssertEqual(RFBKeysym.modifier(for: 0xFFEA), .option)
        XCTAssertEqual(RFBKeysym.modifier(for: 0xFFEB), .command)
        XCTAssertEqual(RFBKeysym.modifier(for: 0xFFEC), .command)
        XCTAssertEqual(RFBKeysym.modifier(for: 0xFFE7), .command)
        XCTAssertNil(RFBKeysym.modifier(for: 0xFF7E))
        XCTAssertNil(RFBKeysym.modifier(for: 0xFE03))
        XCTAssertNil(RFBKeysym.modifier(for: 0x61))
        XCTAssertEqual(Set(RFBModifier.allCases.map(\.rawValue)), Set(CGEventInput.modifierNames))
    }

    func testPlainAndShiftedCharactersAreTyped() {
        XCTAssertEqual(actions([(0x68, true), (0x68, false), (0x69, true), (0x69, false)]),
                       [.type("h"), .type("i")])
        XCTAssertEqual(actions([(0xFFE1, true), (0x48, true), (0x48, false), (0xFFE1, false)]), [.type("H")])
    }

    func testAutoRepeatRepeatsThePress() {
        XCTAssertEqual(actions([(0x61, true), (0x61, true), (0x61, false)]), [.type("a"), .type("a")])
    }

    func testModifiedKeysArePresses() {
        XCTAssertEqual(actions([(0xFFEB, true), (0x61, true), (0x61, false), (0xFFEB, false)]),
                       [.press(key: .character("a"), modifiers: [.command])])
        XCTAssertEqual(actions([(0xFFE3, true), (0xFFE1, true), (0xFF09, true)]),
                       [.press(key: .named(.tab), modifiers: [.control, .shift])])
        XCTAssertEqual(actions([(0xFF0D, true)]), [.press(key: .named(.return), modifiers: [])])
        XCTAssertEqual(actions([(0xFE20, true)]), [.press(key: .named(.tab), modifiers: [.shift])])
    }

    func testReleasedModifiersStopApplying() {
        XCTAssertEqual(actions([(0xFFE3, true), (0x61, true), (0xFFE3, false), (0x62, true)]),
                       [.press(key: .character("a"), modifiers: [.control]), .type("b")])
    }

    func testAltGrAndOptionComposedCharactersAreTyped() {
        // Linux AltGr: ISO_Level3_Shift down, then the level-3 symbol.
        XCTAssertEqual(actions([(0xFE03, true), (0x40, true), (0x40, false), (0xFE03, false)]), [.type("@")])
        // TigerVNC on macOS: Option (Alt_L) held while the composed symbol arrives.
        XCTAssertEqual(actions([(0xFFE9, true), (0xE5, true)]), [.type("å")])
        XCTAssertEqual(actions([(0xFFE9, true), (0xFFE1, true), (0xC5, true)]), [.type("Å")])
        // Option with a named key or alongside Command stays a press.
        XCTAssertEqual(actions([(0xFFE9, true), (0xFF51, true)]),
                       [.press(key: .named(.left), modifiers: [.option])])
        XCTAssertEqual(actions([(0xFFE9, true), (0xFFEB, true), (0x61, true)]),
                       [.press(key: .character("a"), modifiers: [.command, .option])])
    }

    func testLeftAndRightModifiersAreTrackedApart() {
        var tracker = RFBModifierTracker()
        _ = tracker.handle(keysym: 0xFFE1, down: true)
        _ = tracker.handle(keysym: 0xFFE2, down: true)
        _ = tracker.handle(keysym: 0xFFE1, down: false)
        XCTAssertEqual(tracker.activeModifiers, [.shift])
        _ = tracker.handle(keysym: 0xFFE2, down: false)
        XCTAssertEqual(tracker.activeModifiers, [])
        _ = tracker.handle(keysym: 0xFFEB, down: true)
        tracker.reset()
        XCTAssertEqual(tracker.activeModifiers, [])
    }

    func testCommandDigitsArePhoneIntents() {
        XCTAssertEqual(actions([(0xFFEB, true), (0x31, true), (0x31, false), (0x32, true), (0x33, true)]),
                       [.home, .appSwitcher, .spotlight])
        XCTAssertEqual(actions([(0xFFE7, true), (0x31, true)]), [.home])
        XCTAssertEqual(actions([(0xFFEB, true), (0x34, true)]), [.resume])
        XCTAssertEqual(actions([(0xFFEB, true), (0x35, true)]), [.press(key: .character("5"), modifiers: [.command])])
        XCTAssertEqual(actions([(0xFFEB, true), (0xFFE1, true), (0x31, true)]),
                       [.press(key: .character("1"), modifiers: [.command, .shift])])
        XCTAssertEqual(actions([(0x31, true)]), [.type("1")])
    }
}
