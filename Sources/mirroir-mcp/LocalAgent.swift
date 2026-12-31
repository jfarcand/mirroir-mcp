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
// ABOUTME: The background agent of a Mac that uses no relay: it serves the apps of this Mac, and the live viewer.
// ABOUTME: Installs it, or installs it again with the options it has, from the menu bar app.

import Foundation

/// The background agent as the menu bar app installs it.
enum LocalAgent {

    /// What to install, from the `arguments` of the agent that is there. One that is there keeps its options.
    ///
    /// - Throws: `RelaySwitch.Failure.ownPlist` when its options are not ones `install-agent` writes.
    static func config(arguments: [String]?) throws -> InstallAgentConfig {
        guard let arguments, let command = arguments.firstIndex(of: ServeCommand.commandName) else {
            return InstallAgentConfig(port: ServeCommand.defaultPort, printOnly: false, viewer: true, start: true)
        }
        do {
            var config = try InstallAgentCommand.parseArguments(Array(arguments.dropFirst(command + 1)))
            config.start = true
            return config
        } catch {
            throw RelaySwitch.Failure.ownPlist(error.localizedDescription)
        }
    }

    /// Install the agent and start it. Slow: it signs a copy of this binary and waits for launchd.
    ///
    /// - Throws: `RelaySwitch.Failure`.
    static func install(paths: InstallAgentPaths = .live) throws {
        let outcome = InstallAgentCommand.installAndStart(
            config: try config(arguments: DoctorViewerCheck.agentArguments(plistPath: paths.plist)), paths: paths,
            sign: ServeSigningIdentity.signWithLocalIdentity, publicSetting: nil, relaySetting: false,
            launchctl: ProcessLaunchctl())
        guard outcome.exitCode == 0 else { throw RelaySwitch.Failure.agent(outcome.standardError) }
    }
}
