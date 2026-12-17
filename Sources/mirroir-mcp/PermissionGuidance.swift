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
// ABOUTME: The fix for a missing macOS privacy grant: which pane, which app to turn on, and the link that opens the pane.
// ABOUTME: Shared by doctor and check_health so both name the same app and the same restart rule.

import Foundation

/// What to tell the user when macOS has not granted a permission mirroir needs.
enum PermissionGuidance {

    /// The first macOS whose Accessibility pane is named "Device Control and Data Access".
    static let deviceControlPaneMacOS = WindowInputPolicy.MacOSVersion(major: 27, minor: 0)
    /// The first macOS that grants it in "System & App Protection Override".
    static let overridePaneMacOS = WindowInputPolicy.MacOSVersion(major: 27, minor: 3)
    /// Apple's guide to the System & App Protection Override pane.
    static let overrideGuideURL = "https://support.apple.com/en-us/149699"

    /// A Privacy & Security pane in System Settings.
    enum Pane: CaseIterable {
        case screenRecording
        case accessibility

        /// The grant's name, the same on every macOS.
        var title: String {
            switch self {
            case .screenRecording: return "Screen Recording"
            case .accessibility: return "Accessibility"
            }
        }

        /// The pane's name in System Settings > Privacy & Security on `macOS`.
        /// macOS 27 renamed the Accessibility pane; 27.3 split it, and its
        /// "Accessibility" pane takes only assistive apps, with no + button.
        func settingsName(on macOS: WindowInputPolicy.MacOSVersion = .current) -> String {
            guard self == .accessibility else { return title }
            if macOS >= PermissionGuidance.overridePaneMacOS { return "System & App Protection Override" }
            return macOS >= PermissionGuidance.deviceControlPaneMacOS ? "Device Control and Data Access" : title
        }

        /// The service name `tccutil reset` takes for the pane.
        var tccService: String {
            switch self {
            case .screenRecording: return "ScreenCapture"
            case .accessibility: return "Accessibility"
            }
        }

        /// The link that opens the pane directly (`open "<url>"`).
        var url: String {
            switch self {
            case .screenRecording:
                return "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
            case .accessibility:
                return "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
            }
        }
    }

    /// The sentence telling the user how to grant `pane` to `grantee`, what
    /// holds this process's grants (nil when macOS names nothing usable).
    static func hint(_ pane: Pane, grantee: HostApp.Grantee?,
                     macOS: WindowInputPolicy.MacOSVersion = .current) -> String {
        let app = grantee.map { "\"\($0.displayName)\"" }
            ?? "the app that runs mirroir-mcp (your terminal, editor or AI client)"
        var text = "Open System Settings > Privacy & Security > \(pane.settingsName(on: macOS)) "
            + "(open \"\(pane.url)\") and turn on \(app)"
        if case .app(_, _, let location?) = grantee {
            // Claude Code's own claude.app sits under Application Support and
            // is listed beside the Claude app: the location tells them apart.
            text += ", the app at \(location): the list can show another app with a similar name. "
                + "If it is not listed, add it with the + button (press Cmd+Shift+G and paste that path)."
        } else {
            text += "."
            if case .server = grantee {
                text += " If it is not listed, add it with the + button."
            }
        }
        if pane == .accessibility, macOS >= overridePaneMacOS {
            text += " Add an app that is not listed with the + button. macOS then asks which apps it may "
                + "control: mirroir drives iPhone Mirroring (Apple's guide: \(overrideGuideURL))."
        }
        if pane == .screenRecording {
            text += " Then \(restart(grantee)): Screen Recording takes effect only after a restart."
        }
        return text + " " + staleRefusal(pane, grantee: grantee)
    }

    /// macOS keeps a "Don't Allow" answer: the switch then shows on, or turns
    /// on, while the request is still refused, and no prompt appears. Turning
    /// it off and on again does not clear it; removing the entry does.
    static func staleRefusal(_ pane: Pane, grantee: HostApp.Grantee?) -> String {
        var text = "If it is already on and still fails, macOS may be keeping an old refusal: "
            + "select it, remove it with the − button, then add it and turn it on again"
        if let id = grantee?.bundleID {
            text += " (or run: tccutil reset \(pane.tccService) \(id))"
        }
        return text + "."
    }

    /// How a new Screen Recording grant reaches `grantee`.
    static func restart(_ grantee: HostApp.Grantee?) -> String {
        switch grantee {
        case .app(let name, _, _):
            return "quit and reopen \"\(name)\""
        case .serveAgent:
            // The serve agent's bundle is a launchd job, not an app to quit.
            return "restart the agent (launchctl kickstart -k gui/$(id -u)/\(InstallAgentCommand.label))"
        case .server:
            // The server answers for itself, so it restarts with the client that starts it.
            return "quit and reopen the app that started mirroir-mcp (your AI client)"
        case nil:
            return "quit and reopen the app that runs mirroir-mcp"
        }
    }
}
