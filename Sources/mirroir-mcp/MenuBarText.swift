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
// ABOUTME: The words of the menu bar app: its menu, its notices, its questions and its setup window.
// ABOUTME: One place, so the menu, the window and the tests name each thing the same way.

import Foundation
import HelperLib

/// The menu bar app's text.
enum MenuBarText {

    // MARK: - The menu

    static let relay = "Relay"
    static let phone = "iPhone"
    static let certificate = "Certificate"
    static let copyAddress = "Copy this Mac's address"
    static let addApp = "Add an app…"
    static let removeEvery = "Remove every app…"
    static let dashboard = "Relay dashboard…"
    static let watch = "Watch the iPhone"
    static let pause = "Pause control"
    static let resume = "Resume control"
    static func updateApp(_ version: String) -> String { "Update to \(version)" }
    static let updateAppNote = "mirroir restarts, and what an app is doing on the iPhone stops."
    static func updating(_ version: String) -> String { "Updating to \(version)" }
    static let checkForUpdates = "Check for updates"
    static let checkingForUpdates = "Checking for updates"
    static func updateAnswer(_ answer: UpdateCheck.Answer) -> String {
        switch answer {
        case .newer(let version): return "\(version) is ready to install."
        case .latest(let version): return "mirroir \(version) is the newest version."
        case .unreachable: return "The check got no answer. Is this Mac online?"
        case .off: return "Update checks are off in mirroir's settings (updateCheck)."
        }
    }
    static let openAtLogin = "Open at login"
    static let quit = "Quit mirroir"
    static let off = "Off. Apps keep their access for later."
    static let onPaused = "On, control paused by you"
    static let offNotPaired = "Off. Turn on to use this iPhone from anywhere."
    static let notPaired = "Not paired"
    static let connectLocalApp = "Connect an app on this Mac…"
    static let notConnected = "Not connected"
    static let switching = "One moment…"
    static let offUntilDecided = "Off until you decide"
    static let notOrdered = "not ordered by this Mac"

    static func on(_ host: String) -> String { host.isEmpty ? "On" : "On, \(host)" }

    static let permissions = "Permissions…"
    static let permissionsWindow = "Permissions"

    /// What the menu and the page's list call a level.
    static func level(_ level: CallerRules.Level) -> String {
        switch level {
        case .everything: return "Everything"
        case .lookOnly: return "Look only"
        case .chosen: return "Chosen by you"
        case .removed: return "Removed"
        }
    }

    /// The live viewer's name among the apps with access.
    static let viewer = "Live viewer"

    // MARK: - An app's submenu

    static func signsInFrom(_ host: String) -> String { "Signs in from \(host)" }
    static func allowed(_ day: String) -> String { "Allowed \(day)" }
    static func lastUsed(_ moment: String) -> String { "Last used \(moment)" }
    static func level(_ level: String, lastUsed moment: String) -> String { "\(level), last used \(moment)" }
    static func remove(_ app: String) -> String { "Remove \(app)…" }

    // MARK: - Notices

    static let failed = "That did not work"
    static let copyDetails = "Copy the details"
    static let setUpTitle = "mirroir is not set up"
    static let setUpText = "It needs two macOS permissions to see and tap the iPhone."
    static let setUp = "Set it up"
    static let revokedTitle = "This Mac was revoked"
    static let revokedText = "Someone signed in to your relay account, or the relay's operator, revoked it. "
        + "Its address no longer works. Pair again to get a new one."
    static let keyRefusedTitle = "The relay no longer knows this Mac"
    static let keyRefusedText = "It refused this Mac's key, so its address does not work. Pair again to get a new one."
    static let unfinishedTitle = "Setup is not finished"
    static let unfinishedText = "The relay is being turned on, or a permission is still off."
    static let continueSetup = "Continue setup"
    static let outdatedTitle = "The background agent is older than this app"
    static let outdatedText = "Updating it restarts it, which takes a few seconds."
    static let update = "Update it"
    static let pairAgain = "Pair this Mac again"
    static let alarmTitle = "mirroir turned the relay off"
    static let alarmText = "Someone else got a certificate for this Mac's address. "
        + "They could pose as this Mac to your apps."
    static let alarmButton = "See what to do…"
    static let grantTitle = "mirroir needs a permission"
    static let openSettings = "Open System Settings"
    static let relayDownTitle = "The relay is not connected"
    static let restart = "Restart the relay"
    static let phoneTitle = "The iPhone is not connected"
    static let phoneText = "Lock the iPhone and keep it near this Mac, then connect it."
    static let connectPhone = "Connect"
    static let showCode = "Show the code…"
    static func hasAccess(_ app: String) -> String { "\(app) has access" }
    static func accessGiven(_ level: String) -> String {
        "What it may do: \(level). To change that or remove it, open Permissions… in the mirroir menu."
    }

    static let requests = "Requests"
    static let requestsElsewhere = "shown in another window"

    /// The app chose its name, and nothing checks it: the title never says it as a fact.
    static func asks(count: Int = 1) -> String {
        count == 1 ? "An app asks to use this iPhone" : "\(count) apps ask to use this iPhone"
    }
    static func asked(name: String, host: String, seconds: UInt64) -> String {
        "It calls itself “\(name)” and returns to \(host). Asked \(seconds) seconds ago."
    }

    static let choiceNotSent = "mirroir could not tell the agent what this app may do, so the choice before it stands. "
        + "Change it in Permissions once the app is allowed."

    // MARK: - Questions

    static let cancel = "Cancel"
    static func removeQuestion(_ app: String) -> String { "Remove \(app)?" }
    static let removeText = "Its access to this iPhone ends at once. To use it again, you approve it again."
    static let removeButton = "Remove"
    static let removeEveryQuestion = "Remove every app?"
    static let removeEveryText = "Every app you allowed loses its access to this iPhone at once. "
        + "Machine clients keep theirs until you run `mirroir-mcp auth client remove`."
    static let alarmQuestion = "Did you order this certificate?"
    static let alarmKeepOff = "Keep the relay off"
    static let alarmPairAgain = "No, get a new address"
    static let alarmOrdered = "Yes, I ordered it"

    /// What the owner reads before answering an alarm.
    static func alarmDetails(_ alarms: [CertificateAlarm]) -> String {
        alarms.map { "Found: " + CertificateWatchReport.describe($0) }.joined(separator: "\n")
            + "\n\nIf you did not order it, someone who controls the relay's DNS or holds this Mac's relay key may "
            + "be able to pose as this Mac. A new address makes the old one useless to them."
    }

    // MARK: - The setup window

    static let windowTitle = "Set up mirroir"
    static let relayWindow = "Turn on the relay"
    static let plansTitle = "Use this iPhone from anywhere"
    static let askingRelay = "Asking the relay"
    static let relayPitch = "With the relay, Claude or ChatGPT reach your iPhone from the web or your phone. "
        + "You approve each app on this Mac, and the relay cannot read what passes."
    static let requestWindow = "An app asks for access"
    static let requestNotice = "Open the mirroir menu to see its code, or to refuse it."
    static let addAppTitle = "Add an app"
    static func addAppText(_ address: String) -> String {
        "In Claude or ChatGPT, add a connector with this address:\n\n\(address)\n\n"
            + "When the app asks for access, its code shows in this menu."
    }

    /// Who issues the certificate, from its terms' address: the settings can name another authority.
    static func authority(termsURL: String) -> String {
        let host = URL(string: termsURL)?.host ?? termsURL
        return host == "letsencrypt.org" || host.hasSuffix(".letsencrypt.org") ? "Let’s Encrypt" : host
    }

    static let tryAgain = "Try again"
    static let notNow = "Not now"
    static let done = "Done"

    /// `text` without the terminal's "Press r": the window has a button for it.
    static func withoutKeys(_ text: String) -> String {
        text.replacingOccurrences(of: " " + RelayConsoleText.recheckToRetry, with: "")
    }
}
