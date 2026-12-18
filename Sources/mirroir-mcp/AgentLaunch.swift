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
// ABOUTME: Starts the serve LaunchAgent: launchctl bootout when it is loaded, a bounded wait for the unload, then bootstrap.
// ABOUTME: Shared by `install-agent --start` and the relay terminal app, which also builds its relay configuration here.

import Darwin
import Foundation

/// Loads the agent `install-agent` wrote into the user's login session (`gui/<uid>`).
enum AgentLaunch {

    /// Why the agent could not be started. Each description names what launchctl said.
    enum Failure: LocalizedError, Equatable {
        /// The agent was loaded, and was still loaded after the wait for its bootout.
        case stillLoaded(label: String, output: String)
        case bootstrapFailed(status: Int32, output: String)

        var errorDescription: String? {
            switch self {
            case .stillLoaded(let label, let output):
                return "The running agent \(label) did not stop: \(output)"
            case .bootstrapFailed(let status, let output):
                return "launchctl bootstrap failed (\(status)): \(output)"
            }
        }
    }

    /// How often, and how far apart, a bootout is checked for having unloaded the agent.
    static let unloadChecks = 20
    static let unloadCheckInterval: TimeInterval = 0.25

    /// The user's login session domain.
    static func domain(uid: uid_t) -> String { "gui/\(uid)" }

    /// The agent's service target in that domain.
    static func service(label: String, uid: uid_t) -> String { domain(uid: uid) + "/" + label }

    /// Exits 0 when the agent is loaded.
    static func printArguments(label: String, uid: uid_t) -> [String] { ["print", service(label: label, uid: uid)] }

    static func bootoutArguments(label: String, uid: uid_t) -> [String] { ["bootout", service(label: label, uid: uid)] }

    static func bootstrapArguments(plist: String, uid: uid_t) -> [String] { ["bootstrap", domain(uid: uid), plist] }

    /// Start the agent of `plist`, replacing the running one so it picks up the plist as written.
    ///
    /// - Throws: `Failure`.
    static func start(label: String = InstallAgentCommand.label, plist: String, uid: uid_t = getuid(),
                      launchctl: any LaunchctlRunning,
                      sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) throws {
        let probe = printArguments(label: label, uid: uid)
        if launchctl.run(probe).status == 0 {
            let bootout = launchctl.run(bootoutArguments(label: label, uid: uid))
            // launchd tears the old job down after bootout returns: bootstrap waits until it is gone.
            var unloaded = false
            for _ in 0..<unloadChecks {
                if launchctl.run(probe).status != 0 {
                    unloaded = true
                    break
                }
                sleep(unloadCheckInterval)
            }
            guard unloaded else { throw Failure.stillLoaded(label: label, output: bootout.output) }
        }
        let bootstrap = launchctl.run(bootstrapArguments(plist: plist, uid: uid))
        guard bootstrap.status == 0 else {
            throw Failure.bootstrapFailed(status: bootstrap.status, output: bootstrap.output)
        }
    }
}

/// launchctl itself, run as a child process.
struct ProcessLaunchctl: LaunchctlRunning {
    static let path = "/bin/launchctl"

    func run(_ arguments: [String]) -> LaunchctlResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.path)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return LaunchctlResult(status: -1, output: error.localizedDescription)
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return LaunchctlResult(status: process.terminationStatus,
                               output: String(decoding: data, as: UTF8.self)
                                   .trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

extension InstallAgentCommand {

    /// The agent of a Mac enrolled with a relay as `hostname`: public mode at that name, the
    /// tunnel, and, when `acme` is given, the certificate by ACME, started once written.
    /// serve's own parser judges the flags, as it does for a typed `install-agent`.
    ///
    /// - Throws: `CLIArgumentError` for a setting serve refuses.
    static func relayConfig(hostname: String, caFile: String?,
                            acme: ACMECertificateManager.Options?) throws -> InstallAgentConfig {
        var arguments = ["--public-url", "https://\(hostname)", relayFlag, startFlag]
        arguments += caFile.map { [relayCAFileFlag, $0] } ?? []
        if let acme {
            arguments += [acmeAgreeFlag, acmeDirectoryFlag, acme.directoryURL]
            arguments += acme.contact.map { [acmeEmailFlag, $0] } ?? []
            arguments += acme.caFile.map { [acmeCAFileFlag, $0] } ?? []
        }
        return try parseArguments(arguments)
    }

    /// Install the agent, then start it when `config.start` asks. The command line and the
    /// relay terminal app both come here; neither prints until it returns.
    static func installAndStart(config: InstallAgentConfig, paths: InstallAgentPaths, sign: (String) -> String?,
                                publicSetting: PublicServe.Options?, relaySetting: Bool,
                                launchctl: any LaunchctlRunning) -> InstallAgentOutcome {
        var outcome = install(config: config, paths: paths, sign: sign, publicSetting: publicSetting,
                              relaySetting: relaySetting)
        guard config.start, outcome.exitCode == 0 else { return outcome }
        do {
            try AgentLaunch.start(plist: paths.plist, launchctl: launchctl)
            outcome.standardOutput += "\nStarted the agent."
        } catch {
            outcome = InstallAgentOutcome(exitCode: 1, standardOutput: outcome.standardOutput,
                                          standardError: "Error: \(error.localizedDescription)")
        }
        return outcome
    }
}
