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
// ABOUTME: Doctor's report on the live viewer: whether serve runs it, on which loopback ports, and whether its password file is usable.
// ABOUTME: Read-only: it never creates the password, starts a listener or captures the screen.

import Foundation
import HelperLib

/// Whether the viewer is set up, as `mirroir-mcp doctor` shows it.
enum DoctorViewerCheck {

    static let name = "Viewer"

    /// Check the live settings, the installed agent and the password file.
    static func run() -> DoctorCheck {
        verdict(enabled: isOn(plistPath: InstallAgentPaths.live.plist),
                passwordFile: ViewerPassword.defaultPath,
                viewerPort: EnvConfig.viewerPort, vncPort: EnvConfig.vncPort, dragMode: EnvConfig.viewerDragMode)
    }

    /// Whether serve runs the viewer: settings.json turns it on, or the agent's own `--viewer`.
    static func isOn(setting: Bool = EnvConfig.viewer, plistPath: String) -> Bool {
        setting || agentRunsViewer(plistPath: plistPath)
    }

    /// Whether the installed LaunchAgent starts serve with `--viewer`.
    static func agentRunsViewer(plistPath: String) -> Bool {
        agentArguments(plistPath: plistPath)?.contains("--viewer") ?? false
    }

    /// The installed LaunchAgent's `ProgramArguments`, or nil when there is no readable agent.
    static func agentArguments(plistPath: String) -> [String]? {
        guard let data = FileManager.default.contents(atPath: plistPath),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return plist["ProgramArguments"] as? [String]
    }

    /// The check for a viewer that is `enabled` or not, with its password at `passwordFile`.
    static func verdict(enabled: Bool, passwordFile: String, viewerPort: Int, vncPort: Int,
                        dragMode: String) -> DoctorCheck {
        guard enabled else {
            return DoctorCheck(name: name, status: .passed,
                               detail: "off (serve --viewer, or install-agent --viewer, turns it on)", fixHint: nil)
        }
        let ports = "page 127.0.0.1:\(viewerPort), VNC 127.0.0.1:\(vncPort), drag mode \(dragMode)"
        do {
            _ = try ViewerPassword.load(path: passwordFile)
        } catch {
            return DoctorCheck(name: name, status: .failed,
                               detail: "on (\(ports)), password unusable: \(error.localizedDescription)",
                               fixHint: "Run `mirroir-mcp install-agent --viewer`, which creates "
                                   + "\(passwordFile) readable by you alone.")
        }
        return DoctorCheck(name: name, status: .passed, detail: "on (\(ports)), password file ok", fixHint: nil)
    }
}
