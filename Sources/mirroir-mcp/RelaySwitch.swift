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
// ABOUTME: Turns the relay tunnel of the installed agent on or off, keeping the agent's port and viewer.
// ABOUTME: Off leaves the enrolment and every grant in place, so on needs no new pairing and no new approval.

import Foundation
import HelperLib

/// The relay on/off switch of the menu bar app.
enum RelaySwitch {

    /// Why the switch did nothing. Each description names the fix.
    enum Failure: LocalizedError, Equatable {
        case noAgent
        /// settings.json turns the relay on, which no agent argument can turn off.
        case setInSettings
        /// The agent serves the owner's own public name, which the relay's would replace.
        case ownAddress(String, install: String)
        /// The agent's relay runs with options the switch could not give back.
        case ownOptions(install: String)
        /// The agent's plist holds an option `install-agent` does not write.
        case ownPlist(String)
        case agent(String)

        var errorDescription: String? {
            switch self {
            case .noAgent: return "The background agent is not installed: set up the relay first."
            case .setInSettings:
                return "Your settings.json turns the relay on. Set serveRelay to false there, then run "
                    + "`launchctl kickstart -k gui/$(id -u)/\(InstallAgentCommand.label)` and open mirroir again."
            case .ownAddress(let host, let install):
                return "This Mac serves its own address, \(host), which the relay would replace. To give it up, take "
                    + "servePublicURL out of settings.json if it is there, run `\(install)`, open mirroir again and "
                    + "turn the relay on."
            case .ownOptions(let install):
                return "The relay runs with a certificate or options of your own, which this switch could not bring "
                    + "back. To turn it off, run `\(install)`."
            case .ownPlist(let problem):
                return "The background agent's file, ~/Library/LaunchAgents/\(InstallAgentCommand.label).plist, was "
                    + "edited by hand, and changing it here would lose that: \(problem)"
            case .agent(let message): return message
            }
        }
    }

    /// Whether an agent started with `arguments` holds the relay tunnel for `hostname`. An agent left
    /// from an earlier pairing serves another name, so it does not count.
    ///
    /// - Parameter setting: whether settings.json turns the relay on.
    static func isOn(arguments: [String]?, hostname: String?, setting: Bool = EnvConfig.serveRelay) -> Bool {
        guard let arguments, setting || arguments.contains(InstallAgentCommand.relayFlag) else { return false }
        guard let hostname, let flag = arguments.firstIndex(of: "--public-url"),
              let url = arguments[safe: flag + 1] else { return true }
        return URL(string: url)?.host?.lowercased() == hostname.lowercased()
    }

    /// The agent to install so the relay is `on`, from the `arguments` of the one installed.
    /// On keeps the port and the viewer, and leaves an agent already on for `hostname` exactly as it is.
    ///
    /// - Throws: `Failure` when there is no agent to turn off or the change would lose the owner's own
    ///   options, or what serve says of arguments it refuses.
    static func config(on: Bool, arguments: [String]?, hostname: String, acme: ACMECertificateManager.Options,
                       serve: ([String]) throws -> ServeConfig = ServeCommand.parseArguments) throws -> InstallAgentConfig {
        let relay = try InstallAgentCommand.relayConfig(hostname: hostname, caFile: nil, acme: acme)
        guard let arguments, let command = arguments.firstIndex(of: ServeCommand.commandName) else {
            guard on else { throw Failure.noAgent }
            return relay
        }
        let options = Array(arguments.dropFirst(command + 1))
        do { _ = try InstallAgentCommand.parseArguments(options) } catch {
            throw Failure.ownPlist(error.localizedDescription)
        }
        // Read as serve reads them, so what settings.json adds to the agent counts too.
        let running = try serve(options)
        var current = InstallAgentConfig(port: running.port, printOnly: false, viewer: running.viewer != nil,
                                         publicMode: running.publicMode, relay: running.relay, start: true)
        let install = "mirroir-mcp install-agent --port \(running.port)"
            + (running.viewer != nil ? " --viewer" : "") + " \(InstallAgentCommand.startFlag)"
        let servedName = current.publicMode?.publicURL.host.lowercased()
        let servesHostname = servedName == hostname.lowercased()
        if on {
            if current.relay != nil, servesHostname { return current }
            // With the relay on, another name is the one of an earlier pairing.
            if current.relay == nil, let servedName, !servesHostname { 
                throw Failure.ownAddress(servedName, install: install)
            }
            current.publicMode = relay.publicMode
            current.relay = relay.relay
            return current
        }
        if current.relay != nil {
            guard !servesHostname || (current.publicMode == relay.publicMode && current.relay == relay.relay) else {
                throw Failure.ownOptions(install: install)
            }
            // Public mode at the relay's name is reachable only through the tunnel.
            current.publicMode = nil
        }
        current.relay = nil
        return current
    }

    /// Turn the relay on or off by installing and starting the agent again.
    ///
    /// - Throws: `Failure`, or what `config` throws.
    static func set(on: Bool, hostname: String, acme: ACMECertificateManager.Options,
                    paths: InstallAgentPaths = .live) throws {
        if !on, EnvConfig.serveRelay { throw Failure.setInSettings }
        let config = try config(on: on, arguments: DoctorViewerCheck.agentArguments(plistPath: paths.plist),
                                hostname: hostname, acme: acme)
        let outcome = InstallAgentCommand.installAndStart(
            config: config, paths: paths, sign: ServeSigningIdentity.signWithLocalIdentity,
            publicSetting: nil, relaySetting: false, launchctl: ProcessLaunchctl())
        guard outcome.exitCode == 0 else { throw Failure.agent(outcome.standardError) }
    }
}
