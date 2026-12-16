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
// ABOUTME: iPhone Mirroring's own interstitial strings, in English and the Mac's language, keyed by what unblocks them.
// ABOUTME: Matches the words a blocked window shows to the one move that frees the session.

import AppKit
import Foundation
import HelperLib

/// What frees a blocked mirroring session.
enum SessionBlockMove: String, Sendable, CaseIterable, Codable {
    case approveOnMac
    case turnOnMacWiFi
    case turnOnMacBluetooth
    case waitForCameraOrMicrophone
    case lockIPhone
    case unlockIPhone
    case pressConnect
    case reconnectIPhone
    case waitWhileConnecting
    case pressResume
    case clearOnMac
    case reopenMirroring
    case unlockMac
    case showMirroring
    case reopenAfterQuit

    /// Whether only the user can make this move. The agent has no tool for the
    /// Mac's own windows, settings or prompts, nor for the iPhone's side button;
    /// it can only wait out a connection that is still forming, or restart iPhone
    /// Mirroring when a plain "Connection Paused" outlasts Resume.
    var needsUser: Bool {
        switch self {
        case .waitForCameraOrMicrophone, .waitWhileConnecting, .pressResume: return false
        default: return true
        }
    }

    /// The next move, worded for the agent to relay to the user.
    var advice: String {
        switch self {
        case .approveOnMac:
            return "This needs the user: a Mac Touch ID or password prompt is showing. Ask them "
                + "to approve or cancel it on the Mac; a password is never typed for them."
        case .turnOnMacWiFi:
            return "This needs the user: turn on Wi-Fi on the Mac, then retry."
        case .turnOnMacBluetooth:
            return "This needs the user: turn on Bluetooth on the Mac, then retry."
        case .waitForCameraOrMicrophone:
            return "The iPhone's camera or microphone is in use; the session connects once it "
                + "is released. Wait, then retry."
        case .lockIPhone:
            return "The iPhone was used directly. Any input action presses Connect, which takes the "
                + "iPhone back even while it is unlocked. If this screen stays after that, ask the user "
                + "to lock the iPhone (press its side button), then retry."
        case .unlockIPhone:
            return "Connect was pressed and the screen stayed, so this needs the user: unlock the "
                + "iPhone once with its passcode (needed after a restart), lock it again, then "
                + "retry. A passcode is never typed for them."
        case .pressConnect:
            return "Press Connect or Try Again in the mirroring window once, then retry. If the "
                + "same screen comes back, the iPhone is unlocked or out of range."
        case .reconnectIPhone:
            return "This needs the user: keep the iPhone near the Mac, powered on and recently "
                + "unlocked, with Bluetooth and Wi-Fi on, then press Try Again in the mirroring "
                + "window. Retry once they say it is back."
        case .waitWhileConnecting:
            return "iPhone Mirroring is still connecting. Wait a few seconds, then retry."
        case .pressResume:
            return "An input tool presses Resume, and restarts iPhone Mirroring when that does "
                + "not reconnect it. If it is still paused after one, call restart_mirroring once; "
                + "if it pauses again, the iPhone needs the user (locked, nearby, Bluetooth and "
                + "Wi-Fi on)."
        case .clearOnMac:
            return "Clear it in the iPhone Mirroring window on the Mac, then retry."
        case .unlockMac:
            return "This needs the user: unlock the Mac, then retry. iPhone Mirroring stops while "
                + "the Mac's screen is locked, and nothing can be read from it or sent to it. If "
                + "the window then says the Mac was locked, press Connect in it once."
        case .reopenAfterQuit:
            return "This needs the user: open iPhone Mirroring again, then retry. It was running "
                + "earlier and is gone now, and that is a stop: nothing reopens it for the agent."
        case .showMirroring:
            return "This needs the user: show iPhone Mirroring again (click its icon in the Dock), "
                + "then retry. A hidden window can still be read, but input sent to it is lost."
        case .reopenMirroring:
            // The restart sentence rests on one report (GitHub #101, macOS 27.0.1):
            // after a WindowServer crash, Accessibility returned the application
            // element for every app's windows until the Mac was restarted.
            return "Accessibility cannot read the iPhone Mirroring window, and its frame shows "
                + "neither the iPhone's status bar nor a known interruption, so whether it is "
                + "connected cannot be told; a screenshot shows what it displays. This needs the "
                + "user: quit and reopen iPhone Mirroring, then retry. If it stays this way, "
                + "Accessibility itself may be broken (seen after a WindowServer crash): logging "
                + "out did not fix that, restarting the Mac did."
        }
    }
}

/// The interstitial strings iPhone Mirroring draws, grouped by the move that
/// clears each one, resolved to normalized fragments a label can contain.
///
/// The keys are the app's own localization keys (its English text), read from
/// the `ScreenContinuityUI` framework inside the app, so the match follows the
/// Mac's language without a hand-kept translation list. A key with several
/// paragraphs contributes each one as its own fragment.
struct InterstitialPhrases: Sendable {

    /// One move and the fragments that identify it.
    struct Entry: Sendable, Equatable {
        let move: SessionBlockMove
        let fragments: [String]
    }

    /// Entries in priority order: the first whose fragment a label contains
    /// wins. Camera and microphone come before the iPhone-in-use case because
    /// some languages word "iPhone Camera in Use" around "iPhone in Use", and a
    /// specific failure comes before the generic "Connecting to" it embeds.
    let entries: [Entry]

    /// Normalized titles of the buttons that resume or dismiss an
    /// interruption: English plus the Mac's language.
    let resumeControlTitles: Set<String>

    /// Localization keys of iPhone Mirroring's interstitials, by move, in
    /// priority order. Credential prompts also match on a text field, which
    /// `SessionBlockClassifier` checks first.
    static let appKeys: [(SessionBlockMove, [String])] = [
        (.approveOnMac, [
            "Authenticate to access %@. Touch\u{00A0}ID or enter your password to continue.",
            "Authenticate to access %@. Enter your password to continue.",
            "Touch\u{00A0}ID or enter the Mac login for “%@” to continue.",
            "Your macOS user password or Touch\u{00A0}ID is required to access your iPhone with iPhone Mirroring.",
        ]),
        (.turnOnMacWiFi, ["Wi‑Fi Off", "Turn on Mac Wi‑Fi to connect.", "Turn on Mac WLAN to connect."]),
        (.turnOnMacBluetooth, ["Bluetooth Off", "Turn on Mac Bluetooth to connect."]),
        (.waitForCameraOrMicrophone, [
            "iPhone Camera in Use", "iPhone Microphone in Use",
            "iPhone Mirroring will connect when iPhone camera is no longer in use.",
            "iPhone Mirroring will connect when iPhone microphone is no longer in use.",
        ]),
        (.lockIPhone, [
            "iPhone in Use",
            "iPhone Mirroring timed out due to iPhone use while connecting.\n\nLock your iPhone before connecting.",
            "iPhone Mirroring ended due to iPhone use.\n\nLock your iPhone to connect.",
            "iPhone Mirroring ended due to iPhone use.",
            "Lock your iPhone to connect.\n\niPhone Mirroring will connect when iPhone is no longer in use.",
        ]),
        (.unlockIPhone, ["Unlock Your iPhone"]),
        (.pressConnect, ["Unable to Connect to iPhone", "Timed Out", "iPhone Mirroring timed out connecting."]),
        (.waitWhileConnecting, ["Connecting to %@", "Connecting to"]),
        (.reconnectIPhone, ["Connection Interrupted", "iPhone Not Found"]),
        (.pressResume, ["Connection Paused"]),
    ]

    /// Localization keys of the buttons that resume or dismiss an
    /// interruption: the camera dialog's OK, the pause overlay's Resume, and
    /// the Try Again and Connect of the in-use and timed-out screens.
    static let resumeControlKeys: [String] = ["OK", "Resume", "Try Again", "Connect"]

    /// The framework inside iPhone Mirroring.app that carries its strings.
    static let stringsFrameworkPath = "Contents/Frameworks/ScreenContinuityUI.framework"

    /// Fragments shorter than this are dropped: a stray word or punctuation
    /// would match unrelated labels.
    static let minFragmentLength = 4

    /// Phrases resolved for this Mac: English plus the Mac's language, read
    /// from the installed iPhone Mirroring app. English alone when the app or
    /// its strings cannot be found.
    static let live = InterstitialPhrases(localize: liveLocalizer(bundleID: EnvConfig.mirroringBundleID))

    /// Build the table, asking `localize` for every rendering of each key.
    init(localize: (String) -> [String]) {
        resumeControlTitles = Set(
            Self.resumeControlKeys.flatMap { [$0] + localize($0) }.map(Self.normalize))
        entries = Self.appKeys.map { move, keys in
            var seen = Set<String>()
            let fragments = keys.flatMap { key in ([key] + localize(key)).flatMap(Self.fragments) }
                .filter { seen.insert($0).inserted }
            return Entry(move: move, fragments: fragments)
        }
    }

    /// Whether a button titled `label` resumes or dismisses an interruption:
    /// its title, in English or the Mac's language, is one of
    /// `resumeControlKeys`. A button with no title never is.
    func isResumeControl(label: String?) -> Bool {
        guard let label else { return false }
        let normalized = Self.normalize(label)
        return !normalized.isEmpty && resumeControlTitles.contains(normalized)
    }

    /// The move for the first entry, in priority order, whose fragment one of
    /// `labels` contains; nil when none matches.
    func move(for labels: [String]) -> SessionBlockMove? {
        let normalized = labels.map(Self.normalize)
        return entries.first { entry in
            entry.fragments.contains { fragment in normalized.contains { $0.contains(fragment) } }
        }?.move
    }

    /// Lower-cased, with typographic spaces, hyphens and apostrophes folded to
    /// plain ones and runs of whitespace collapsed.
    static func normalize(_ text: String) -> String {
        let folded = text.lowercased()
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{2011}", with: "-")
            .replacingOccurrences(of: "\u{2019}", with: "'")
        return folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The literal parts of `phrase`, one per paragraph, normalized. A
    /// paragraph with a placeholder keeps only its longest literal part: a
    /// short tail such as "to continue." would match unrelated screens.
    static func fragments(_ phrase: String) -> [String] {
        phrase.components(separatedBy: .newlines).compactMap { paragraph in
            paragraph.components(separatedBy: "%@")
                .map { normalize($0).trimmingCharacters(in: CharacterSet(charactersIn: " “”\"")) }
                .max { $0.count < $1.count }
        }.filter { $0.count >= minFragmentLength }
    }

    /// Reads each key's rendering in the Mac's languages from the installed
    /// app's strings framework. The languages are named explicitly: this
    /// process has no localized bundle of its own, so a plain lookup answers
    /// in the framework's development language, English, on every Mac.
    static func liveLocalizer(bundleID: String) -> (String) -> [String] {
        guard let bundle = stringsBundle(bundleID: bundleID) else { return { _ in [] } }
        let languages = macLocalizations(available: bundle.localizations, preferred: Locale.preferredLanguages)
        return { key in
            // iPhone Mirroring ships with macOS 15 and later; naming the
            // localization needs 15.4, so 15.0 to 15.3 read English only.
            guard #available(macOS 15.4, *) else { return [] }
            return languages.map {
                bundle.localizedString(forKey: key, value: key, table: nil,
                                       localizations: [Locale.Language(identifier: $0)])
            }
        }
    }

    /// The localizations of `available` that match the Mac's `preferred`
    /// languages, most preferred first: a regional one (fr_CA) and its
    /// language (fr) can both match, and their texts can differ.
    static func macLocalizations(available: [String], preferred: [String]) -> [String] {
        Bundle.preferredLocalizations(from: available, forPreferences: preferred)
    }

    /// The bundle inside the installed iPhone Mirroring app that carries its
    /// strings, or nil when the app or the framework is not found.
    static func stringsBundle(bundleID: String) -> Bundle? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .flatMap { Bundle(url: $0.appendingPathComponent(stringsFrameworkPath)) }
    }
}
