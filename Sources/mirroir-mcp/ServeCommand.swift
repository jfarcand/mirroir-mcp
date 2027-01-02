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
// ABOUTME: CLI command that serves the MCP tools over HTTP on loopback, and with --public-url over HTTPS with OAuth too.
// ABOUTME: Same server, same permission policy and same one-call-at-a-time order as stdio; a bearer credential is mandatory.

import Darwin
import Foundation
import HelperLib

/// Configuration parsed from `serve` arguments.
struct ServeConfig: Equatable {
    let port: UInt16
    let tokenFile: String
    let allowedOrigins: Set<String>
    /// The live viewer's ports and password file, when it runs.
    var viewer: ViewerOptions?
    /// Public mode, when `--public-url` (or `servePublicURL`) turns it on.
    var publicMode: PublicServe.Options?
    /// The relay tunnel, when `--relay` (or `serveRelay`) asks for it.
    var relay: RelayServe.Options?
}

/// A `serve` command line refused for a reason no other command has.
enum ServeArgumentError: LocalizedError, Equatable {
    case skipPermissionsRefused(String)
    case publicOptionWithoutURL(String)
    case relayWithoutPublicURL
    case relayOptionWithoutRelay(String)
    case acmeOptionWithoutAgreement(String)

    var errorDescription: String? {
        switch self {
        case .skipPermissionsRefused(let option):
            return "'\(option)' is not accepted by serve: over HTTP, tools are opened only by "
                + "listing them in permissions.json"
        case .publicOptionWithoutURL(let option):
            return "'\(option)' configures public mode, which only --public-url turns on"
        case .relayWithoutPublicURL:
            return "--relay forwards clients to public mode: give --public-url https://<the hostname "
                + "`mirroir-mcp relay status` shows> as well"
        case .relayOptionWithoutRelay(let option):
            return "'\(option)' configures the relay tunnel, which only --relay turns on"
        case .acmeOptionWithoutAgreement(let option):
            return "'\(option)' configures the certificate serve obtains by ACME, which only --acme-agree-tos "
                + "turns on"
        }
    }
}

/// Runs the MCP server behind an HTTP endpoint on `127.0.0.1`, and in public
/// mode behind an HTTPS endpoint on every interface as well.
///
/// Usage: `mirroir-mcp serve [--port N] [--token-file PATH] [--allow-origin ORIGIN]... [--viewer ...]
/// [--public-url URL ...]`
enum ServeCommand {

    /// The word after `mirroir-mcp`.
    static let commandName = "serve"

    /// The port used when `--port` is not given.
    static let defaultPort: UInt16 = 8765

    /// Exit status when a listener that had started stops serving. Not 0, so
    /// the LaunchAgent's `KeepAlive` starts the server again.
    static let listenerFailureExitCode: Int32 = 1

    static var usage: String {
        """
        Usage: mirroir-mcp serve [options]

        Serves the MCP tools over HTTP at http://127.0.0.1:<port>\(MCPHTTPEndpoint.path), for an
        agent on another machine that reaches this Mac through an SSH port forward.
        This listener is on loopback only and requires the bearer token on every request;
        --public-url adds an HTTPS listener for clients that connect directly.
        Run it inside your login session: `mirroir-mcp install-agent` sets that up.

        Options:
          --port <n>              Port to listen on (default: \(defaultPort))
          --token-file <path>     File holding the bearer token
                                  (default: \(ServeToken.defaultPath))
          --allow-origin <origin> Accept requests whose Origin header is this value.
                                  Repeatable. By default every Origin is refused.
          --viewer                Also serve the live viewer: a page and WebSocket at
                                  http://127.0.0.1:<viewer-port>/ (open it with `mirroir-mcp viewer`) and
                                  a VNC port for Screen Sharing or TigerVNC (the password
                                  in \(ViewerPassword.defaultPath)). Both on loopback only.
          --viewer-port <n>       Port of the viewer's page (default: \(TimingConstants.viewerPort))
          --vnc-port <n>          Port for VNC clients (default: \(TimingConstants.vncPort))
          --public-url <url>      Also serve https://<host>/mcp on every interface, for a
                                  client such as claude.ai that reaches this Mac directly.
                                  It takes OAuth access tokens only (never the token above):
                                  run `mirroir-mcp auth approve` on this Mac when an
                                  application asks. With --viewer, the
                                  page is at https://<host>\(PublicListenerRouter.viewerPrefix)/.
          --public-port <n>       Port of the public listener (default: \(TimingConstants.servePublicPort))
          --tls-cert <path>       Certificate chain it serves (default: \(EnvConfig.serveTLSCertificate))
          --tls-key <path>        Its EC private key, mode 0600 (default: \(EnvConfig.serveTLSKey))
          --relay                 Also hold a tunnel to the relay this Mac is enrolled with
                                  (`mirroir-mcp relay enroll`), so clients reach the public
                                  listener through it and this Mac needs no inbound port.
          --relay-ca-file <path>  PEM certificates trusted for a relay whose certificate a
                                  private authority issued, instead of the system roots.
          --acme-agree-tos        With --relay: you agree to the ACME authority's terms of
                                  service, so serve obtains and renews the certificate for
                                  the relay hostname itself (ACME tls-alpn-01, through the relay).
          --acme-directory <url>  The ACME directory (default: \(EnvConfig.letsEncryptDirectoryURL))
          --acme-email <address>  Contact address given to the authority (default: none)
          --acme-ca-file <path>   PEM certificates trusted for the directory's own certificate,
                                  instead of the system roots (a test authority such as Pebble).
          --help, -h              Show this help

        Tools are limited by permissions.json, read as the stdio server reads it:
        ./.mirroir-mcp/ first, then \(PermissionPolicy.globalConfigDir)/.
        """
    }

    /// Parse a `serve` command line.
    ///
    /// - Throws: `CLIArgumentError` for an unknown option or a missing or bad
    ///   value; `ServeArgumentError` for an attempt to skip permissions.
    static func parseArguments(_ args: [String]) throws -> ServeConfig {
        var port = defaultPort
        var tokenFile = ServeToken.defaultPath
        var allowedOrigins: Set<String> = []
        var viewer = EnvConfig.viewer
        var viewerPort = try parsePort(String(EnvConfig.viewerPort), flag: "viewerPort")
        var vncPort = try parsePort(String(EnvConfig.vncPort), flag: "vncPort")
        var publicURL = EnvConfig.servePublicURL
        var publicPort = try parsePort(String(EnvConfig.servePublicPort), flag: "servePublicPort")
        var certificatePath = EnvConfig.serveTLSCertificate
        var keyPath = EnvConfig.serveTLSKey
        var publicFlags: [String] = []
        var relay = EnvConfig.serveRelay
        var relayCAFile = EnvConfig.relayCAFile.isEmpty ? nil : EnvConfig.relayCAFile
        var relayFlags: [String] = []
        var acmeAgreeTOS = EnvConfig.acmeAgreeTOS
        var acmeDirectory = EnvConfig.acmeDirectoryURL
        var acmeEmail = EnvConfig.acmeContactEmail
        var acmeCAFile = EnvConfig.acmeCAFile
        var acmeFlags: [String] = []

        var i = 0
        func value(for flag: String) throws -> String {
            try CLIArguments.value(after: flag, in: args, at: &i)
        }

        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--port":
                port = try parsePort(try value(for: arg), flag: arg)
            case "--token-file":
                tokenFile = (try value(for: arg) as NSString).expandingTildeInPath
            case "--allow-origin":
                allowedOrigins.insert(try value(for: arg))
            case "--viewer":
                viewer = true
            case "--viewer-port":
                viewerPort = try parsePort(try value(for: arg), flag: arg)
            case "--vnc-port":
                vncPort = try parsePort(try value(for: arg), flag: arg)
            case "--public-url":
                publicURL = try value(for: arg)
            case "--public-port":
                publicPort = try parsePort(try value(for: arg), flag: arg)
                publicFlags.append(arg)
            case "--tls-cert":
                certificatePath = (try value(for: arg) as NSString).expandingTildeInPath
                publicFlags.append(arg)
            case "--tls-key":
                keyPath = (try value(for: arg) as NSString).expandingTildeInPath
                publicFlags.append(arg)
            case "--relay":
                relay = true
            case "--relay-ca-file":
                relayCAFile = (try value(for: arg) as NSString).expandingTildeInPath
                relayFlags.append(arg)
            case "--acme-agree-tos":
                acmeAgreeTOS = true
                relayFlags.append(arg)
            case "--acme-directory":
                acmeDirectory = try value(for: arg)
                acmeFlags.append(arg)
            case "--acme-email":
                acmeEmail = try value(for: arg)
                acmeFlags.append(arg)
            case "--acme-ca-file":
                acmeCAFile = (try value(for: arg) as NSString).expandingTildeInPath
                acmeFlags.append(arg)
            case _ where PermissionPolicy.skipPermissionsOptions.contains(arg):
                throw ServeArgumentError.skipPermissionsRefused(arg)
            default:
                throw CLIArguments.unrecognized(arg, command: commandName)
            }
            i += 1
        }
        let options = viewer
            ? ViewerOptions(viewerPort: viewerPort, vncPort: vncPort, passwordFile: ViewerPassword.defaultPath)
            : nil
        var publicMode: PublicServe.Options?
        if !publicURL.isEmpty {
            publicMode = PublicServe.Options(publicURL: try PublicURL(publicURL), port: publicPort,
                                             certificatePath: certificatePath, keyPath: keyPath)
        } else if let flag = publicFlags.first {
            throw ServeArgumentError.publicOptionWithoutURL(flag)
        }
        if !relay, let flag = (relayFlags + acmeFlags).first { throw ServeArgumentError.relayOptionWithoutRelay(flag) }
        if relay, publicMode == nil { throw ServeArgumentError.relayWithoutPublicURL }
        if !acmeAgreeTOS, let flag = acmeFlags.first { throw ServeArgumentError.acmeOptionWithoutAgreement(flag) }
        var certificate: ACMECertificateManager.Options?
        if acmeAgreeTOS {
            guard URL(string: acmeDirectory)?.scheme == "https" else {
                throw CLIArgumentError.invalidValue(flag: "--acme-directory", value: acmeDirectory,
                                                    expected: "an https URL")
            }
            certificate = ACMECertificateManager.Options(directoryURL: acmeDirectory,
                                                         contact: acmeEmail.isEmpty ? nil : acmeEmail,
                                                         caFile: acmeCAFile.isEmpty ? nil : acmeCAFile)
        }
        return ServeConfig(port: port, tokenFile: tokenFile, allowedOrigins: allowedOrigins, viewer: options,
                           publicMode: publicMode,
                           relay: relay ? RelayServe.Options(caFile: relayCAFile, certificate: certificate) : nil)
    }

    /// A port number from a command line: 1 to 65535.
    ///
    /// - Throws: `CLIArgumentError.invalidValue` for anything else.
    static func parsePort(_ raw: String, flag: String) throws -> UInt16 {
        guard let port = UInt16(raw), port > 0 else {
            throw CLIArgumentError.invalidValue(
                flag: flag, value: raw, expected: "a port number from 1 to 65535")
        }
        return port
    }

    /// Start the server and serve until the process is told to stop. Returns
    /// only when it could not start: 1 for a token file or a port it cannot
    /// use, 2 for refused arguments.
    static func run(arguments: [String]) -> Int32 {
        let config: ServeConfig
        let token: String
        do {
            config = try parseArguments(arguments)
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return CLIDispatch.usageExitCode
        }
        var password: String?
        var publicMode: PublicServe.Prepared?
        var relay: RelayServe.Prepared?
        // Where the tunnel sends each stream: the public listener, and the ACME responder while it validates.
        let routes = RelayStreamRoutes()
        var certificates: ACMECertificateManager?
        do {
            token = try ServeToken.load(path: config.tokenFile)
            if let viewer = config.viewer { password = try ViewerPassword.load(path: viewer.passwordFile) }
            if let options = config.publicMode {
                if let relayOptions = config.relay {
                    relay = try RelayServe.prepare(relayOptions, publicHost: options.publicURL.host)
                    if let acme = relayOptions.certificate {
                        certificates = try RelayCertificateStartup.manager(
                            hostname: options.publicURL.host, options: acme, publicOptions: options, routes: routes)
                    }
                }
                do {
                    publicMode = try PublicServe.prepare(options, oauthDirectory: OAuthStateFile.defaultDirectory,
                                                         sharingDirectory: SharingStateFile.defaultDirectory,
                                                         viewer: config.viewer != nil)
                } catch where certificates != nil && RelayCertificateStartup.isCertificateError(error) {
                    // The tunnel comes up first; the public listener starts once ACME has written a certificate.
                    DebugLog.persist("serve", "no servable certificate for \(options.publicURL.host) yet "
                        + "(\(error.localizedDescription)); obtaining one by ACME through the relay")
                }
            }
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return 1
        }

        // With public mode off nothing else drops what is too old about past guests.
        if config.publicMode == nil { ShareLog(isServe: false).forgetOld() }

        // Public mode accepts owner-made machine clients, so it says so in server/discover.
        let (server, registry) = MirroirMCP.startServer(
            skipPermissions: false, transport: .http,
            extensions: publicMode == nil ? [] : [OAuthMetadata.clientCredentialsExtension],
            configOverrides: ServeConfigSettings.values(of: config))
        let mainThread = SerialJobLoop()
        let exitOnFailure: @Sendable (String) -> Void = { reason in
            DebugLog.persist("serve", "a listener stopped serving (\(reason)); exiting")
            Darwin.exit(listenerFailureExitCode)
        }
        // The static token admits loopback clients on the MCP endpoint and signs the viewer's one-time links;
        // the public listener has gates of its own and never takes it.
        let gate = AccessGate(credential: .serveToken(token))
        var viewer: ViewerService?
        if let options = config.viewer, let password {
            let viewerBridge = ActiveTargetWindowBridge(registry: registry)
            do {
                viewer = try ViewerService.start(
                    options: options, access: ViewerAccess(serveToken: token), password: password, allowedOrigins: config.allowedOrigins,
                    caller: ViewerLoopToolCaller(server: server, loop: mainThread, bridge: viewerBridge),
                    bridge: viewerBridge,
                    dragMode: ViewerService.configuredDragMode, onFailure: exitOnFailure)
            } catch {
                fputs("Error: the viewer could not start: \(error.localizedDescription)\n", stderr)
                return 1
            }
            DebugLog.persist("serve", "viewer: http://\(LoopbackListener.host):\(options.viewerPort)/ and "
                + "vnc://\(LoopbackListener.host):\(options.vncPort) (password file \(options.passwordFile))")
        }
        let endpoint = MCPHTTPEndpoint.Config(gate: gate, allowedOrigins: config.allowedOrigins)
        // A listener that stops serving leaves a process nobody can reach.
        // Exiting lets launchd start a fresh one, and releases held input on the way out.
        let listener = NetworkHTTPServer(mode: .loopback(port: config.port), onFailure: exitOnFailure)
        do {
            try listener.start(responder: responder(for: server, endpoint: endpoint, on: mainThread,
                                                    viewer: viewer?.hub))
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return 1
        }
        // The token itself is never printed or logged; only where it lives.
        DebugLog.persist("serve", "mirroir-mcp serve: listening on "
            + "http://\(LoopbackListener.host):\(listener.boundPort ?? config.port)"
            + "\(MCPHTTPEndpoint.path) (token file \(config.tokenFile))")
        // Held for as long as the process serves: the listener lives with it.
        var publicServe: PublicServe?
        // With a relay, every client reaches the public listener from loopback: the tunnel says who each one is.
        let relayed = relay == nil ? nil : RelayedPeers()
        let relayURL = relay?.enrolment.relayURL
        let viewerHub = viewer?.hub
        // Guests watch with the viewer's hub, or with one of their own when the viewer is off.
        let guestHub = config.publicMode == nil ? nil
            : viewerHub ?? ViewerService.guestHub(server: server, loop: mainThread, registry: registry)
        let startPublic: @Sendable (PublicServe.Prepared) throws -> PublicServe = { prepared in
            let started = try PublicServe.start(
                prepared, allowedOrigins: config.allowedOrigins,
                mcpReply: { mcpReply(for: server, endpoint: $0, on: mainThread, viewer: viewerHub) },
                viewerHub: viewerHub, guestHub: guestHub, relayURL: relayURL, relayed: relayed,
                connectPhone: { connectPhone(registry, on: mainThread) }, onFailure: exitOnFailure)
            let publicURL = prepared.options.publicURL
            DebugLog.persist("serve", "public: \(publicURL.origin)\(MCPHTTPEndpoint.path) on port "
                + "\(started.boundPort ?? prepared.options.port), OAuth access tokens only"
                + (viewerHub == nil ? "" : "; viewer at \(publicURL.origin)\(PublicListenerRouter.viewerPrefix)/"))
            return started
        }
        if let publicMode {
            do {
                publicServe = try startPublic(publicMode)
            } catch {
                fputs("Error: public mode could not start: \(error.localizedDescription)\n", stderr)
                return 1
            }
        }
        if let relay {
            routes.setPublicListener(publicServe?.boundPort)
            let hostname = relay.enrolment.deviceHostname
            var tunnel: RelayServe?
            // A certificate this Mac did not order keeps the tunnel down until the owner acts.
            if !RelayCertificateWatchStartup.alarmHoldsTunnelOff(hostname: hostname) {
                // Held until the process exits, which closes it.
                let started = RelayServe.start(relay, routes: routes, relayed: relayed,
                                               onTunnel: { [certificates] in certificates?.tunnelChanged(up: $0) })
                started.stopAtExit()
                tunnel = started
                if let certificates, let options = config.publicMode {
                    let viewerOn = config.viewer != nil
                    RelayCertificateStartup.run(certificates, running: publicServe, routes: routes, startPublic: {
                        try startPublic(try PublicServe.prepare(options, oauthDirectory: OAuthStateFile.defaultDirectory,
                                                                sharingDirectory: SharingStateFile.defaultDirectory,
                                                                viewer: viewerOn))
                    }, onFailure: exitOnFailure)
                }
            }
            RelayCertificateWatchStartup.watch(
                hostname: hostname, running: tunnel,
                certificatePath: config.publicMode?.certificatePath ?? EnvConfig.serveTLSCertificate)
        }
        mainThread.run()
    }

    /// Bring iPhone Mirroring back as an input tool does, in its turn on `loop`'s thread: opened when
    /// it is not running, its Connect or Resume pressed. True when it is connected.
    static func connectPhone(_ registry: TargetRegistry, on loop: SerialJobLoop) -> Bool {
        loop.perform {
            guard let phone = registry.allTargets.first(where: { $0.profile.name == IPhoneMirroringTarget.configTypeName }) else { return false }
            return phone.input.ensureConnected(tag: "menu") == nil
        } ?? false
    }

    /// How `serve` answers. Headers are judged on the network's threads before
    /// a body is read. A request that passes waits its turn on `loop`'s
    /// thread: one tool call at a time, in arrival order, as on stdio. A call
    /// whose client has gone by the time its turn comes is not run: the screen
    /// it was meant for is no longer the screen showing. A client that leaves
    /// while its call runs cancels it, and the tool stops at its next check.
    /// While an agent's tool call runs, the viewer's clients are told an agent
    /// is driving. A tool call that arrives while the OCR warm-up runs waits
    /// for it before taking its turn, so the loop stays free for the viewer.
    /// Every path the loopback MCP listener answers with anything but 404.
    static let loopbackPaths = [MCPHTTPEndpoint.path]

    static func responder(
        for server: MCPServer, endpoint: MCPHTTPEndpoint.Config, on loop: SerialJobLoop, viewer: ViewerHub? = nil,
        warmUp: TextRecognitionWarmUp = .shared
    ) -> HTTPResponder {
        HTTPResponder(
            refuse: { MCPHTTPEndpoint.refusalBeforeBody($0, config: endpoint, report: $1) },
            respond: mcpReply(for: server, endpoint: endpoint, on: loop, viewer: viewer, warmUp: warmUp))
    }

    /// How an MCP request that passed `endpoint`'s head checks is answered,
    /// on whichever listener it arrived: the loopback one or the public one.
    static func mcpReply(
        for server: MCPServer, endpoint: MCPHTTPEndpoint.Config, on loop: SerialJobLoop, viewer: ViewerHub? = nil,
        warmUp: TextRecognitionWarmUp = .shared
    ) -> @Sendable (HTTPRequest, any HTTPExchangeChannel) -> HTTPReply {
        { request, channel in
            MCPHTTPEndpoint.respond(to: request, config: endpoint, channel: channel) { rpc, call in
                if TextRecognitionWarmUp.callWaits(method: rpc.method, toolName: rpc.params?.getToolName()) {
                    warmUp.waitUntilFinished(isCancelled: { call.isCancelled })
                }
                return loop.perform {
                    guard !call.isCancelled else { return nil }
                    guard let viewer, rpc.method == "tools/call" else { return server.handleRequest(rpc, call: call) }
                    return viewer.duringAgentCall { server.handleRequest(rpc, call: call) }
                }
            }
        }
    }
}
