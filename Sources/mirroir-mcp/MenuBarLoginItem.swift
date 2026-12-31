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
// ABOUTME: Whether the menu bar app opens at login: a LaunchAgent plist that opens the app, written or removed.
// ABOUTME: A LaunchAgent, because an app signed without a developer team cannot register itself as a login item.

import Foundation

/// The menu bar app's login item.
enum MenuBarLoginItem {

    /// The launchd label, and the plist's file name.
    static let label = "dev.mirroir.app.login"
    static let openTool = "/usr/bin/open"

    static var livePath: String { NSHomeDirectory() + "/Library/LaunchAgents/\(label).plist" }

    /// Why the app cannot open at login. The description names the fix.
    enum Failure: LocalizedError, Equatable {
        case notInstalled

        var errorDescription: String? {
            "Drag mirroir to your Applications folder and open it from there first."
        }
    }

    /// Whether login opens the app at `appPath`: an entry for a copy that moved does not count.
    static func isOn(appPath: String, plist path: String = livePath) -> Bool {
        DoctorViewerCheck.agentArguments(plistPath: path) == [openTool, appPath]
    }

    /// Whether `appPath` lasts: not the disk image, nor the read-only copy macOS runs a downloaded app from.
    static func isInstalled(appPath: String) -> Bool {
        !appPath.hasPrefix("/Volumes/") && !appPath.contains("/AppTranslocation/")
    }

    /// The job: open the app once, in the login session. Quit stays quit until the next login.
    static func job(appPath: String) -> [String: Any] {
        ["Label": label, "ProgramArguments": [openTool, appPath], "RunAtLoad": true,
         "LimitLoadToSessionType": "Aqua"]
    }

    /// Open the app at `appPath` at login, or stop doing so.
    ///
    /// - Throws: `Failure.notInstalled` for an app that is not in a lasting place, or the plist's write or remove error.
    static func set(_ on: Bool, appPath: String, plist path: String = livePath) throws {
        let files = FileManager.default
        guard on else {
            if files.fileExists(atPath: path) { try files.removeItem(atPath: path) }
            return
        }
        guard isInstalled(appPath: appPath) else { throw Failure.notInstalled }
        try files.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                  withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: job(appPath: appPath), format: .xml, options: 0)
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
