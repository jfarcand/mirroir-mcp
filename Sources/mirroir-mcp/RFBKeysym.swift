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
// ABOUTME: Translates RFB KeyEvents (X11 keysyms) into mirroir's input vocabulary: typed text, press_key names and modifiers, phone intents.
// ABOUTME: A value-type modifier tracker turns the down/up stream into presses; Cmd+1/2/3 become Home, App Switcher and Spotlight.

import Foundation
import HelperLib

/// A modifier, named as `press_key` and `hold_keys` name it.
enum RFBModifier: String, CaseIterable, Comparable, Sendable {
    /// Command (Super or Meta keysyms).
    case command
    /// Control.
    case control
    /// Option (Alt keysyms).
    case option
    /// Shift.
    case shift

    static func < (lhs: RFBModifier, rhs: RFBModifier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// A non-modifier key a keysym stands for.
enum RFBKey: Equatable, Sendable {
    /// A character, typed as text.
    case character(Character)
    /// A special key, by its `press_key` name.
    case named(KeyName)
}

/// What a key press asks the phone to do.
enum RFBKeyAction: Equatable, Sendable {
    /// Type this text (`type_text`): a character with at most Shift and
    /// Option held.
    case type(String)
    /// Press a key with modifiers (`press_key`), modifiers in name order.
    case press(key: RFBKey, modifiers: [RFBModifier])
    /// Cmd+1: go to the Home Screen.
    case home
    /// Cmd+2: open the App Switcher.
    case appSwitcher
    /// Cmd+3: open Spotlight.
    case spotlight
    /// Cmd+4: resume a paused iPhone Mirroring session.
    case resume
}

/// X11 keysym tables (keysyms from X11 `keysymdef.h`; the RFC 6143 7.5.4
/// table lists the common ones).
enum RFBKeysym {
    /// Keysyms that are modifiers.
    ///
    /// Super and Meta are Command: TigerVNC's macOS viewer sends Command as
    /// Super_L/Super_R and Option as Alt_L/Alt_R (KeyboardMacOS.mm), and
    /// mirroir's browser client does the same. noVNC on a Mac shifts its keys
    /// instead (left Command as Alt_L), so under noVNC left Command arrives
    /// as Option. Mode_switch and ISO_Level3_Shift (AltGr) are not modifiers
    /// here: they select a layout level, and the character keysym that
    /// follows already carries their effect. Screen Sharing.app's mapping is
    /// not documented and has not been measured.
    static let modifiers: [UInt32: RFBModifier] = [
        0xFFE1: .shift, 0xFFE2: .shift,          // Shift_L, Shift_R
        0xFFE3: .control, 0xFFE4: .control,      // Control_L, Control_R
        0xFFE7: .command, 0xFFE8: .command,      // Meta_L, Meta_R
        0xFFE9: .option, 0xFFEA: .option,        // Alt_L, Alt_R
        0xFFEB: .command, 0xFFEC: .command,      // Super_L, Super_R
    ]

    /// Special keysyms with a `press_key` equivalent. Keys iOS has no
    /// press_key name for (forward Delete, Insert, function keys, Page
    /// Up/Down) are absent and ignored.
    static let namedKeys: [UInt32: KeyName] = [
        0xFF08: .delete,                          // BackSpace (the Mac "delete" key)
        0xFF09: .tab,                             // Tab
        0xFF0D: .return,                          // Return
        0xFF8D: .return,                          // KP_Enter
        0xFF1B: .escape,                          // Escape
        0xFF51: .left, 0xFF52: .up, 0xFF53: .right, 0xFF54: .down,
        0xFF96: .left, 0xFF97: .up, 0xFF98: .right, 0xFF99: .down, // KP arrows
    ]

    /// ISO_Left_Tab: rfbproto asks servers to read it as a shifted Tab.
    static let isoLeftTab: UInt32 = 0xFE20
    /// Home and End: iOS moves to the start and end of a document with
    /// Command+Up and Command+Down.
    static let home: UInt32 = 0xFF50
    /// End keysym.
    static let end: UInt32 = 0xFF57
    /// First keypad digit keysym (KP_0); KP_9 is 9 higher.
    private static let keypadZero: UInt32 = 0xFFB0
    /// EuroSign, the one legacy (pre-Unicode block) keysym recognised:
    /// TigerVNC sends it for the euro sign. Other legacy blocks are ignored.
    static let euroSign: UInt32 = 0x20AC
    /// Offset of the Unicode keysym block: keysym = 0x01000000 + code point.
    private static let unicodeBase: UInt32 = 0x0100_0000

    /// The modifier a keysym stands for, if it is one.
    static func modifier(for keysym: UInt32) -> RFBModifier? {
        modifiers[keysym]
    }

    /// The key a non-modifier keysym stands for, with any modifier it implies,
    /// or nil for a keysym with no equivalent (lock keys, function keys,
    /// legacy non-Latin-1 keysym blocks).
    static func key(for keysym: UInt32) -> (key: RFBKey, impliedModifiers: [RFBModifier])? {
        if let named = namedKeys[keysym] { return (.named(named), []) }
        switch keysym {
        case isoLeftTab: return (.named(.tab), [.shift])
        case home: return (.named(.up), [.command])
        case end: return (.named(.down), [.command])
        case euroSign: return (.character("€"), [])
        case keypadZero...(keypadZero + 9):
            return character(UInt32(UInt8(ascii: "0")) + keysym - keypadZero).map { ($0, []) }
        case 0x20...0x7E, 0xA0...0xFF:
            // Latin-1 keysyms equal their code points.
            return character(keysym).map { ($0, []) }
        case (unicodeBase + 0x20)...(unicodeBase + 0x10_FFFF):
            return character(keysym - unicodeBase).map { ($0, []) }
        default:
            return nil
        }
    }

    private static func character(_ codePoint: UInt32) -> RFBKey? {
        guard let scalar = Unicode.Scalar(codePoint), scalar.properties.generalCategory != .control else {
            return nil
        }
        return .character(Character(scalar))
    }
}

/// Tracks which modifiers are down and turns key-down events into actions.
///
/// Left and right keys are tracked separately, so releasing one Shift while
/// the other stays down keeps Shift held. Key-up events of ordinary keys
/// produce nothing; a repeated key-down (client-side auto-repeat) produces
/// the press again.
struct RFBModifierTracker: Equatable, Sendable {
    private var pressedModifierKeysyms: Set<UInt32> = []

    /// A tracker with nothing held.
    init() {}

    /// Modifiers currently held, in name order.
    var activeModifiers: [RFBModifier] {
        Set(pressedModifierKeysyms.compactMap(RFBKeysym.modifier(for:))).sorted()
    }

    /// Feed one KeyEvent; returns the action it triggers, if any.
    mutating func handle(keysym: UInt32, down: Bool) -> RFBKeyAction? {
        if RFBKeysym.modifier(for: keysym) != nil {
            if down { pressedModifierKeysyms.insert(keysym) } else { pressedModifierKeysyms.remove(keysym) }
            return nil
        }
        guard down, let resolved = RFBKeysym.key(for: keysym) else { return nil }
        let key = resolved.key
        let held = Set(activeModifiers).union(resolved.impliedModifiers).sorted()
        if held == [.command], case .character(let character) = key, let intent = Self.intents[character] {
            return intent
        }
        if case .character(let character) = key, held.allSatisfy({ $0 == .shift || $0 == .option }) {
            // The keysym already carries the case and any Option composition
            // (TigerVNC looks the symbol up with Shift and Option applied, and
            // a browser reports Option+e as the composed character), so
            // neither modifier adds anything to the text.
            return .type(String(character))
        }
        return .press(key: key, modifiers: held)
    }

    /// Release everything, for when the client disconnects or loses focus.
    mutating func reset() {
        pressedModifierKeysyms.removeAll()
    }

    /// Command+digit shortcuts that drive the phone itself.
    static let intents: [Character: RFBKeyAction] = [
        "1": .home,
        "2": .appSwitcher,
        "3": .spotlight,
        "4": .resume,
    ]
}
