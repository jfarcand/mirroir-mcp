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
// ABOUTME: `mirroir-mcp relay` with no verb: opens the terminal app on the real system, or prints the manual steps.
// ABOUTME: The live dependencies: the stores on disk, the pairing, the ACME directory, launchctl, the agent and the pasteboard.

import AppKit
import Foundation
import HelperLib

extension RelayConsole {

    /// Run the terminal app, or print the manual steps when there is no screen to draw on: a
    /// build without the library, a pipe or a dumb terminal, or a library that refuses to open.
    ///
    /// - Returns: The exit code: 0 after quit or the manual steps, 1 when the terminal failed.
    static func run() -> Int32 {
        run(display: RelayConsoleDisplay.canDraw() ? RelayConsoleDisplay.make() : nil, dependencies: .live(),
            output: { print($0) }, installSignals: HeldInputReleaseOnExit.install)
    }

    /// Run on `display`, or print the manual steps through `output` when there is none or it
    /// will not open. `installSignals` makes SIGTERM, SIGINT and SIGHUP give the terminal back.
    static func run(display: (any RelayConsoleDisplaying)?, dependencies: Dependencies,
                    output: (String) -> Void, installSignals: () -> Void) -> Int32 {
        let manualSteps = RelayConsoleText.manualSteps(hostname: dependencies.enrolment()?.deviceHostname)
        guard let display else {
            output(manualSteps)
            return 0
        }
        installSignals()
        do {
            try display.open()
        } catch {
            DebugLog.record(RelayCommand.commandName, "terminal app did not open: \(error.localizedDescription)")
            output(manualSteps)
            return 0
        }
        RelayConsoleDisplay.opened(display)
        DebugLog.fileOnly = true
        let code = RelayConsole(dependencies: dependencies).run(on: display)
        DebugLog.fileOnly = false
        RelayConsoleDisplay.closed()
        display.close()
        return code
    }
}

extension RelayConsole.Dependencies {

    /// The real system: the stores in their default places, the relay at relay.mirroir.dev, the
    /// ACME directory the settings name, and the agent `install-agent` writes.
    static func live() -> RelayConsole.Dependencies {
        let relayDirectory = RelayEnrolmentStore.defaultDirectory
        let oauthDirectory = OAuthStateFile.defaultDirectory
        let paths = InstallAgentPaths.live
        let acme = ACMECertificateManager.Options(
            directoryURL: EnvConfig.acmeDirectoryURL,
            contact: EnvConfig.acmeContactEmail.isEmpty ? nil : EnvConfig.acmeContactEmail,
            caFile: EnvConfig.acmeCAFile.isEmpty ? nil : EnvConfig.acmeCAFile)
        let enrolment: @Sendable () -> RelayEnrolment? = { try? RelayEnrolmentStore.load(from: relayDirectory) }
        return RelayConsole.Dependencies(
            macFacts: {
                let executable = URL(fileURLWithPath: InstallAgentCommand.invokedExecutablePath())
                    .resolvingSymlinksInPath().path
                return RelayConsoleState.MacFacts(
                    version: MirroirVersion.current, macOS: DoctorCommand.checkMacOSVersion(),
                    canCreateKeys: RelayDeviceKeyStore().canCreateKeys,
                    channel: InstallChannel.of(executable: executable) {
                        FileManager.default.fileExists(atPath: $0 + "/.git")
                    },
                    enrolledHostname: enrolment()?.deviceHostname)
            },
            enrolment: enrolment,
            agentInstalled: {
                DoctorViewerCheck.agentArguments(plistPath: paths.plist)?.contains(InstallAgentCommand.relayFlag) == true
            },
            pair: { progress, confirm in
                var environment = RelayCommand.Environment()
                environment.progress = progress
                environment.confirm = confirm
                // The terminal app is the terminal: the question is asked on its Confirm screen.
                environment.isTerminal = { true }
                let request = RelayCommand.Enrol(endpoint: try RelayEndpoint(RelayConsoleText.defaultRelayURL),
                                                 token: .pairing, caFile: nil, newKey: false)
                _ = try RelayCommand.perform(.enrol(request), environment: environment)
            },
            fetchTerms: {
                guard let url = URL(string: acme.directoryURL) else {
                    throw ACMEError.unexpected("the ACME directory \(acme.directoryURL) is not a URL")
                }
                return try ACMETerms.fetch(directoryURL: url,
                                           transport: try ACMEURLSessionTransport(trustedCAFile: acme.caFile))
            },
            installAgent: { hostname in
                do {
                    let config = try InstallAgentCommand.relayConfig(hostname: hostname, caFile: nil, acme: acme)
                    return InstallAgentCommand.installAndStart(
                        config: config, paths: paths, sign: ServeSigningIdentity.signWithLocalIdentity,
                        publicSetting: nil, relaySetting: false, launchctl: ProcessLaunchctl())
                } catch {
                    return InstallAgentOutcome(exitCode: 1, standardError: error.localizedDescription)
                }
            },
            agentHealth: {
                guard let token = try? ServeToken.load(path: paths.tokenFile) else {
                    return RelayAgentHealth.unanswered
                }
                return RelayAgentHealth.probe(port: agentPort(plist: paths.plist), token: token)
            },
            agentPhone: {
                guard let token = try? ServeToken.load(path: paths.tokenFile) else {
                    return .init(status: .wait, detail: RelayConsoleText.agentNotAnswering)
                }
                return RelayAgentHealth.phone(port: agentPort(plist: paths.plist), token: token)
            },
            tunnel: {
                let state = RelayTunnelState.load(from: relayDirectory)
                return (state, state?.writerIsAlive ?? false)
            },
            certificate: { hostname in
                RelayCertificateReport.facts(certificatePath: EnvConfig.serveTLSCertificate, hostname: hostname,
                                             stateDirectory: ACMEStore.defaultDirectory, now: Date())
            },
            allowed: {
                // A state file that cannot be read lists nobody; `auth list` names why.
                RelayConsoleState.allowed(grants: (try? OAuthGrantStore(directory: oauthDirectory))?.all() ?? [],
                                          clients: (try? OAuthClientStore(directory: oauthDirectory))?.all() ?? [])
            },
            revoke: { grantID in
                // The same path as `auth revoke <grant-id>`.
                _ = try AuthCommand.perform(.revoke(grantID: grantID), directory: oauthDirectory)
            },
            approvals: ApprovalSocketClient(path: ApprovalSocket.path(in: oauthDirectory)),
            openURL: { text in
                if let url = URL(string: text) { NSWorkspace.shared.open(url) }
            },
            copy: { text in _ = GeneralPasteboard().replaceContents(with: text) })
    }

    /// The port the installed agent serves on: its `--port`, or serve's default.
    static func agentPort(plist: String) -> UInt16 {
        guard let arguments = DoctorViewerCheck.agentArguments(plistPath: plist),
              let flag = arguments.firstIndex(of: "--port"), flag + 1 < arguments.count,
              let port = UInt16(arguments[flag + 1]) else { return ServeCommand.defaultPort }
        return port
    }
}
