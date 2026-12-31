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
// ABOUTME: The connected app's part of the permission policy: which tools, iPhone apps and links its owner lets it use.
// ABOUTME: Asked before permissions.json, which can refuse more and never opens what these rules close.

import Foundation

extension CallerRules {

    /// The app that installs apps. Its name is the same in every language of iOS.
    public static let storeAppName = "App Store"

    /// Web addresses that iOS hands to the App Store or TestFlight.
    static let storeHosts: Set<String> = [
        "apps.apple.com", "itunes.apple.com", "appstore.com", "testflight.apple.com",
    ]

    /// Tools that show every app of the iPhone at once, so an app kept closed is one tap away.
    static let appPickerTools: Set<String> = ["press_app_switcher", "spotlight"]

    /// Why these rules refuse `tool`, or nil.
    public func refusal(tool: String) -> String? {
        if !allows(.of(tool)) {
            let what: String
            switch level {
            case .lookOnly: what = "lets this app look at the screen only"
            case .removed: what = "withdrew this app's access"
            case .chosen, .everything: what = "did not allow this app to do that"
            }
            return "'\(tool)' was refused: the iPhone's owner \(what). " + AgentInstruction.ownerChangesAccess
        }
        if limitsApps, Self.appPickerTools.contains(tool.lowercased()) {
            return "'\(tool)' was refused: the iPhone's owner keeps some apps closed to this app, and it shows "
                + "every app. Open an app with launch_app. " + AgentInstruction.ownerChangesAccess
        }
        return nil
    }

    /// What a switch of its own says of `appName`, whatever the list says: the App Store installs apps,
    /// and the Settings app, under any of `settingsNames`, changes everything else. Nil for other apps.
    func ownSwitch(_ appName: String, settingsNames: [String]) -> Bool? {
        if AppNameKey.key(appName) == AppNameKey.key(Self.storeAppName) { return installApps }
        return AppNameKey.contains(settingsNames, appName) ? changeSettings : nil
    }

    /// Why these rules keep the iPhone app `appName` closed, or nil.
    ///
    /// - Parameter settingsNames: The Settings app's name in each language known.
    public func refusal(app appName: String, settingsNames: [String]) -> String? {
        guard limitsApps, !(ownSwitch(appName, settingsNames: settingsNames) ?? listed(appName) ?? otherApps) else {
            return nil
        }
        return "'\(appName)' was not opened: the iPhone's owner keeps it closed to this app. "
            + AgentInstruction.ownerChangesAccess
    }

    /// Whether `label` names an app these rules close by name. Unlike `refusal(app:settingsNames:)`, text that names
    /// no listed app passes: most text on a screen names none.
    public func closes(named label: String, settingsNames: [String]) -> Bool {
        limitsApps && (ownSwitch(label, settingsNames: settingsNames) ?? listed(label)) == false
    }

    /// Why these rules refuse `url`: it opens the App Store, which they keep closed. Nil otherwise.
    public func refusal(url: String) -> String? {
        guard limitsApps, !installApps else { return nil }
        guard let host = Self.host(of: url) else {
            return "'\(url)' was not opened: the site it leads to cannot be read from it, and the iPhone's owner keeps "
                + "the App Store closed to this app. Write it as https://site/page."
        }
        guard Self.storeHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return nil }
        return refusal(app: Self.storeAppName, settingsNames: [])
    }

    /// The site `url` leads to as a browser reads it: whatever follows the scheme is the host, with or
    /// without slashes. Nil when none can be read.
    static func host(of url: String) -> String? {
        let visible = String(url.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) })
        let rest = visible.replacingOccurrences(of: "^[A-Za-z][A-Za-z0-9+.-]*:(?![0-9]+(/|$))", with: "", options: .regularExpression)
            .drop { $0 == "/" || $0 == "\\" }
        let host = URLComponents(string: "https://" + rest.replacingOccurrences(of: "\\", with: "/"))?.host?
            .lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return host?.isEmpty == false ? host : nil
    }
}

extension PermissionPolicy {

    /// The rules of the app whose call runs now; nil for the owner.
    public var callerRules: CallerRules? { callerSource() }

    func callerDenial(tool: String) -> PermissionDecision? {
        callerRules?.refusal(tool: tool).map { .denied(reason: $0) }
    }

    func callerDenial(app: String) -> PermissionDecision? {
        callerRules?.refusal(app: app, settingsNames: settingsNames).map { .denied(reason: $0) }
    }

    func callerDenial(url: String) -> PermissionDecision? {
        callerRules?.refusal(url: url).map { .denied(reason: $0) }
    }
}
