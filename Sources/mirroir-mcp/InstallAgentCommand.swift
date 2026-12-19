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
// ABOUTME: CLI command that writes the LaunchAgent which keeps `mirroir-mcp serve` running in the login session.
// ABOUTME: Creates the token file when absent and prints the launchctl commands; with --start it starts the agent too.

import Darwin
import Foundation
import HelperLib

/// Configuration parsed from `install-agent` arguments.
struct InstallAgentConfig: Equatable {
    let port: UInt16
    /// Write the plist to standard output and touch nothing.
    let printOnly: Bool
    /// Run the live viewer too, and create its VNC password.
    var viewer = false
    /// Serve public mode too, with these settings.
    var publicMode: PublicServe.Options?
    /// Hold the relay tunnel too, with these settings.
    var relay: RelayServe.Options?
    /// Start the agent once written, replacing a running one (`AgentLaunch`).
    var start = false
}

/// Where `install-agent` reads and writes. Tests point it at a temporary directory.
struct InstallAgentPaths: Equatable {
    /// The absolute path this binary was started from, symlinks kept.
    let executable: String
    /// The app bundle the agent runs from, built around a copy of `executable`.
    let bundle: String
    let plist: String
    let tokenFile: String
    /// The viewer's VNC password, created when the viewer is on.
    let viewerPasswordFile: String
    let log: String

    /// The paths of the user running the command.
    static var live: InstallAgentPaths {
        InstallAgentPaths(
            executable: InstallAgentCommand.invokedExecutablePath(),
            bundle: PermissionPolicy.globalConfigDir + "/\(ServeAppBundle.displayName).app",
            plist: NSHomeDirectory() + "/Library/LaunchAgents/\(InstallAgentCommand.label).plist",
            tokenFile: ServeToken.defaultPath,
            viewerPasswordFile: ViewerPassword.defaultPath,
            log: PermissionPolicy.globalConfigDir + "/serve.log")
    }
}

/// What `install-agent` did: the exit code, and the text for each stream.
struct InstallAgentOutcome: Equatable {
    let exitCode: Int32
    var standardOutput = ""
    var standardError = ""
}

/// Installs the LaunchAgent for `mirroir-mcp serve`.
///
/// A LaunchAgent, not a command typed into an SSH session, because capture and
/// input need the Mac's login session: launchd starts the agent inside it,
/// while a remote shell runs outside it.
///
/// Usage: `mirroir-mcp install-agent [--port N] [--viewer] [--public-url URL ...] [--print]`
enum InstallAgentCommand {

    /// The word after `mirroir-mcp`.
    static let commandName = "install-agent"

    /// The launchd label, and the plist's file name.
    static let label = "dev.mirroir.serve"

    static var usage: String {
        """
        Usage: mirroir-mcp install-agent [options]

        Writes ~/Library/LaunchAgents/\(label).plist, which runs `mirroir-mcp serve`
        in your login session, and creates the token file if there is none.
        The agent runs from its own copy of this binary, in the app bundle
        ~/.mirroir-mcp/\(ServeAppBundle.displayName).app, so macOS lists it by name
        and icon when it asks for Accessibility and Screen Recording. The bundle
        is signed with a self-signed certificate it keeps in your login keychain,
        so those grants hold across upgrades. Run install-agent again after
        upgrading mirroir-mcp.
        It does not start the agent unless --start says so: it prints the command that does.

        Options:
          --port <n>   Port the agent serves on (default: \(ServeCommand.defaultPort))
          --viewer     Serve the live viewer too, and create its VNC password in
                       \(ViewerPassword.defaultPath) if there is none
          --public-url <url>   Serve https://<host>/mcp on every interface too, with OAuth
          --public-port <n>    Port of that listener (default: \(TimingConstants.servePublicPort))
          --tls-cert <path>    Its certificate chain (default: \(EnvConfig.serveTLSCertificate))
          --tls-key <path>     Its EC private key (default: \(EnvConfig.serveTLSKey))
          --relay              Hold a tunnel to the relay this Mac is enrolled with too
                               (`mirroir-mcp relay enroll`); needs --public-url
          --relay-ca-file <path>  PEM certificates trusted for a relay with a private authority
          --acme-agree-tos     With --relay: obtain and renew the certificate by ACME (you agree
                               to the authority's terms of service)
          --acme-directory <url>, --acme-email <address>, --acme-ca-file <path>
                               The ACME settings serve takes (see `mirroir-mcp serve --help`)
          --start      Start the agent once written, replacing the running one
          --print      Print the plist and write nothing
          --help, -h   Show this help
        """
    }

    /// Parse an `install-agent` command line.
    ///
    /// - Throws: `CLIArgumentError` for an unknown option or a missing or bad value.
    static func parseArguments(_ args: [String]) throws -> InstallAgentConfig {
        var port = ServeCommand.defaultPort
        var printOnly = false
        var viewer = false
        var start = false
        var serveArguments: [String] = []
        var i = 0
        func value(for flag: String) throws -> String {
            try CLIArguments.value(after: flag, in: args, at: &i)
        }
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--port":
                port = try ServeCommand.parsePort(try value(for: arg), flag: arg)
            case "--print":
                printOnly = true
            case "--viewer":
                viewer = true
            case startFlag:
                start = true
            case _ where publicFlags.contains(arg):
                serveArguments += [arg, try value(for: arg)]
            case relayFlag, acmeAgreeFlag:
                serveArguments.append(arg)
            case relayCAFileFlag, acmeDirectoryFlag, acmeEmailFlag, acmeCAFileFlag:
                serveArguments += [arg, try value(for: arg)]
            default:
                throw CLIArguments.unrecognized(arg, command: commandName)
            }
            i += 1
        }
        if start, printOnly {
            throw CLIArgumentError.invalidValue(flag: startFlag, value: "--print",
                                                expected: "one of them: --print writes nothing to start")
        }
        // serve's own parser judges the public and relay flags, so the agent is
        // never written with a public mode or a relay serve would refuse.
        let serve = serveArguments.isEmpty ? nil : try ServeCommand.parseArguments(serveArguments)
        return InstallAgentConfig(port: port, printOnly: printOnly, viewer: viewer, publicMode: serve?.publicMode,
                                  relay: serve?.relay, start: start)
    }

    /// Starts the agent once written.
    static let startFlag = "--start"
    /// The `serve` flags of the relay tunnel, passed through to the agent.
    static let relayFlag = "--relay"
    static let relayCAFileFlag = "--relay-ca-file"
    static let acmeAgreeFlag = "--acme-agree-tos"
    static let acmeDirectoryFlag = "--acme-directory"
    static let acmeEmailFlag = "--acme-email"
    static let acmeCAFileFlag = "--acme-ca-file"

    /// The agent's `serve` arguments for `relay`.
    static func relayArguments(_ relay: RelayServe.Options?) -> [String] {
        guard let relay else { return [] }
        var arguments = [relayFlag] + (relay.caFile.map { [relayCAFileFlag, $0] } ?? [])
        if let acme = relay.certificate {
            arguments += [acmeAgreeFlag, acmeDirectoryFlag, acme.directoryURL]
            arguments += acme.contact.map { [acmeEmailFlag, $0] } ?? []
            arguments += acme.caFile.map { [acmeCAFileFlag, $0] } ?? []
        }
        return arguments
    }

    /// The `serve` flags of public mode, passed through to the agent.
    static let publicFlags: Set<String> = ["--public-url", "--public-port", "--tls-cert", "--tls-key"]

    /// The agent's `serve` arguments for `publicMode`: every value spelled
    /// out, so the agent does not depend on settings read at its start.
    static func publicArguments(_ publicMode: PublicServe.Options?) -> [String] {
        guard let publicMode else { return [] }
        return ["--public-url", publicMode.publicURL.origin, "--public-port", String(publicMode.port),
                "--tls-cert", publicMode.certificatePath, "--tls-key", publicMode.keyPath]
    }

    static func run(arguments: [String]) -> Int32 {
        let config: InstallAgentConfig
        do {
            config = try parseArguments(arguments)
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return CLIDispatch.usageExitCode
        }
        let publicSetting: PublicServe.Options?
        let relaySetting: Bool
        do {
            // Settings can turn public mode and the relay on without a flag; serve then runs them.
            let settings = try ServeCommand.parseArguments([])
            publicSetting = settings.publicMode
            relaySetting = settings.relay != nil
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return CLIDispatch.usageExitCode
        }
        let outcome = installAndStart(config: config, paths: .live, sign: ServeSigningIdentity.signWithLocalIdentity,
                                      publicSetting: publicSetting, relaySetting: relaySetting,
                                      launchctl: ProcessLaunchctl())
        if !outcome.standardOutput.isEmpty { print(outcome.standardOutput) }
        if !outcome.standardError.isEmpty { fputs(outcome.standardError + "\n", stderr) }
        return outcome.exitCode
    }

    /// The agent's launchd job. It runs in the graphical login session only
    /// (`Aqua`), starts at login, and is restarted when it dies; it never
    /// holds the token, which `serve` reads from its own file.
    static func plist(executable: String, port: UInt16, logPath: String, viewer: Bool = false,
                      publicMode: PublicServe.Options? = nil, relay: RelayServe.Options? = nil) -> [String: Any] {
        [
            "Label": label,
            "ProgramArguments": [executable, ServeCommand.commandName, "--port", String(port)]
                + (viewer ? ["--viewer"] : []) + publicArguments(publicMode) + relayArguments(relay),
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive",
            "StandardErrorPath": logPath,
        ]
    }

    /// Write the plist, the app bundle and the token file, or print the plist.
    ///
    /// - Parameters:
    ///   - sign: signs the app bundle; `ServeSigningIdentity.signWithLocalIdentity` outside tests.
    ///   - isAdHocSigned: whether the bundle already in place is signed ad hoc,
    ///     so its grants are tied to that one build.
    ///   - publicSetting: the public mode settings.json turns on, used when no flag does.
    ///   - relaySetting: whether settings.json turns the relay tunnel on.
    static func install(config: InstallAgentConfig, paths: InstallAgentPaths,
                        sign: (String) -> String?,
                        isAdHocSigned: (String) -> Bool = ServeSigningIdentity.isAdHocSigned,
                        viewerSetting: Bool = EnvConfig.viewer,
                        publicSetting: PublicServe.Options? = nil,
                        relaySetting: Bool = false) -> InstallAgentOutcome {
        let resolved = URL(fileURLWithPath: paths.executable).resolvingSymlinksInPath().path
        let channel = InstallChannel.of(executable: resolved) {
            FileManager.default.fileExists(atPath: $0 + "/.git")
        }
        if channel == .npx {
            return InstallAgentOutcome(exitCode: 1, standardError:
                "This copy runs from the npx cache, whose path changes. Install with Homebrew first: "
                + "brew install jfarcand/tap/mirroir-mcp")
        }

        let data: Data
        do {
            data = try PropertyListSerialization.data(
                fromPropertyList: plist(executable: ServeAppBundle.executablePath(in: paths.bundle),
                                        port: config.port, logPath: paths.log, viewer: config.viewer,
                                        publicMode: config.publicMode, relay: config.relay),
                format: .xml, options: 0)
        } catch {
            return InstallAgentOutcome(exitCode: 1, standardError: "Error: the plist could not be built: \(error)")
        }
        if config.printOnly {
            return InstallAgentOutcome(
                exitCode: 0, standardOutput: String(decoding: data, as: UTF8.self))
        }

        let replacesAdHoc = isAdHocSigned(paths.bundle)
        // Settings can turn the viewer on without the flag; serve then needs the password too.
        let viewerOn = config.viewer || viewerSetting
        let publicMode = config.publicMode ?? publicSetting
        do {
            // Read it back, new or not: a token file `serve` would refuse must
            // fail here, not every ten seconds under launchd.
            _ = try ServeToken.create(path: paths.tokenFile)
            _ = try ServeToken.load(path: paths.tokenFile)
            if viewerOn {
                _ = try ViewerPassword.create(path: paths.viewerPasswordFile)
                _ = try ViewerPassword.load(path: paths.viewerPasswordFile)
            }
            if let publicMode {
                // The key must sit in a directory only the user can change,
                // and a deploy hook's `install` does not create one.
                try FileManager.default.createDirectory(
                    atPath: (publicMode.keyPath as NSString).deletingLastPathComponent,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: NSNumber(value: PrivateFile.directoryMode)])
            }
            try FileManager.default.createDirectory(
                atPath: (paths.bundle as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true)
            try ServeAppBundle.build(at: paths.bundle, executable: resolved, version: MirroirVersion.current, sign: sign)
            try FileManager.default.createDirectory(
                atPath: (paths.plist as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true)
            try data.write(to: URL(fileURLWithPath: paths.plist), options: .atomic)
        } catch {
            return InstallAgentOutcome(exitCode: 1, standardError: "Error: \(error.localizedDescription)")
        }
        var text = """
            Wrote \(paths.plist) and \(paths.bundle).
            Start it: launchctl bootstrap gui/$(id -u) \(paths.plist)
            Stop it:  launchctl bootout gui/$(id -u)/\(label)
            The token is in \(paths.tokenFile); give it to your MCP client as the header
            Authorization: Bearer <token>.
            The agent serves http://\(LoopbackListener.host):\(config.port)\(MCPHTTPEndpoint.path) \
            and logs to \(paths.log).
            \(grantText)
            """
        if viewerOn {
            text += "\nThe viewer's VNC password is in \(paths.viewerPasswordFile). The page is "
                + "http://\(LoopbackListener.host):\(TimingConstants.viewerPort)/ (it asks for the token) and "
                + "VNC clients connect to vnc://\(LoopbackListener.host):\(TimingConstants.vncPort) through a tunnel."
        }
        if let publicMode {
            text += "\n" + publicModeText(publicMode, viewer: viewerOn)
        }
        if config.relay != nil || relaySetting {
            text += "\n" + relayText
        }
        if replacesAdHoc { text += "\n" + adHocResetText }
        return InstallAgentOutcome(exitCode: 0, standardOutput: text)
    }

    /// How the agent gets its grants, and why an upgrade keeps them.
    static var grantText: String {
        """
        The bundle is signed with the certificate "\(ServeSigningIdentity.commonName)" in your login \
        keychain; the first time, macOS asks whether codesign may use it: choose Always Allow. \
        Turn on "\(ServeAppBundle.displayName)" in System Settings > Privacy & Security > \
        \(PermissionGuidance.Pane.accessibility.settingsName()) \
        and Screen Recording. macOS asks the first time the agent needs them, or lists it switched off. \
        The grants follow the certificate, not the build: after upgrading mirroir-mcp, run \
        install-agent again, then: launchctl kickstart -k gui/$(id -u)/\(label)
        """
    }

    /// What the relay tunnel changes in the public mode steps.
    static var relayText: String {
        """
        Relay: the agent also holds a tunnel to the relay this Mac is enrolled with, so step 2 needs no \
        port forward: clients reach the hostname the relay assigned, which the public URL must name. \
        Enrol before starting the agent (mirroir-mcp relay enroll --relay <url>); \
        `mirroir-mcp relay status` and `mirroir-mcp doctor` show the enrolment and the tunnel. \
        With --acme-agree-tos the agent obtains the certificate for that hostname itself, through the \
        relay, and renews it; the certificate steps below are then done for you.
        """
    }

    /// What the owner sets up once for public mode: the approval command, the
    /// port forward, the certificate and its renewal hook, and the connector URL.
    static func publicModeText(_ publicMode: PublicServe.Options, viewer: Bool) -> String {
        let url = publicMode.publicURL
        let certificate = publicMode.certificatePath
        let key = publicMode.keyPath
        // The deploy hook runs as root, so it names the owner explicitly.
        let owner = NSUserName()
        var text = """
            Public mode: the agent also serves \(url.origin)\(MCPHTTPEndpoint.path) on port \(publicMode.port) \
            of every interface, with OAuth access tokens only (the token above is refused there).
            1. When an application asks for access, run `mirroir-mcp auth approve` on this Mac and type \
            the code it shows on the application's page.
            2. Give \(url.host) a public A record, and forward TCP 443 on your router to port \(publicMode.port) \
            of this Mac.
            3. Put an EC certificate for \(url.host) at \(certificate) and its key at \(key) (mode 0600), \
            in a directory only you can change (install-agent creates \((key as NSString).deletingLastPathComponent) \
            with mode 0700). \
            With certbot, renewals copy themselves there: certbot certonly --key-type ecdsa -d \(url.host) \
            --deploy-hook 'install -o \(owner) -m 0644 "$RENEWED_LINEAGE/fullchain.pem" \(certificate); \
            install -o \(owner) -m 0600 "$RENEWED_LINEAGE/privkey.pem" \(key)'. serve picks up a renewed \
            certificate within \(TimingConstants.tlsReloadPollSeconds) s.
            4. In claude.ai, add a custom connector with the URL \(url.origin)\(MCPHTTPEndpoint.path).
            A machine client such as a CI job gets its own credentials: mirroir-mcp auth client add <name>.
            Check the setup with: mirroir-mcp doctor
            """
        if viewer {
            text += "\nThe viewer is at \(url.origin)\(PublicListenerRouter.viewerPrefix)/ as well."
        }
        return text
    }

    /// The one-time step for a bundle an older install-agent signed ad hoc:
    /// its grants are pinned to that build, and turning the switch off and on
    /// keeps the old pin, so the entries must go before the new ones can be made.
    static var adHocResetText: String {
        """
        The bundle this replaced was signed for its build only, and its grants stay tied to that build. \
        Remove them once: tccutil reset All \(ServeAppBundle.identifier), then restart the agent and \
        turn "\(ServeAppBundle.displayName)" on again in both panes.
        """
    }

    /// The absolute path this process was started from, with symlinks kept.
    /// `install` resolves it to find the install channel and the file it copies.
    static func invokedExecutablePath() -> String {
        var size = UInt32(MAXPATHLEN)
        var buffer = [CChar](repeating: 0, count: Int(size))
        let raw = _NSGetExecutablePath(&buffer, &size) == 0
            ? String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            : CommandLine.arguments[0]
        let absolute = raw.hasPrefix("/")
            ? raw : FileManager.default.currentDirectoryPath + "/" + raw
        // `standardized` drops `.` and `..` without resolving symlinks.
        return URL(fileURLWithPath: absolute).standardized.path
    }
}
