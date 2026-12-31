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
// ABOUTME: Entry point for the mirroir-mcp server.
// ABOUTME: Initializes subsystems, then serves JSON-RPC over stdio; `serve` reuses the same startup over HTTP.

import Darwin
import Foundation
import HelperLib

@main
struct MirroirMCP {
    static func main() {
        // Ignore SIGPIPE so the server doesn't crash when the MCP client
        // disconnects or its stdio pipe closes unexpectedly.
        signal(SIGPIPE, SIG_IGN)

        // Opened from mirroir.app, the binary is the menu bar app. It captures nothing, so it
        // needs none of the isolation below, which would move it out of its bundle.
        if MenuBarApp.isAppLaunch(bundleIdentifier: Bundle.main.bundleIdentifier,
                                  arguments: Array(CommandLine.arguments.dropFirst())) {
            MainActor.assumeIsolated { MenuBarApp.run() }
            Darwin.exit(0)
        }

        // `connect` only passes messages on. It reads no screen, so it skips the isolation too, and a
        // client that starts it waits for nothing.
        let arguments = Array(CommandLine.arguments.dropFirst())
        if case .subcommand(let command, let options) = CLIDispatch.route(arguments),
           command.name == ConnectCommand.commandName {
            Darwin.exit(CLIDispatch.execute(command, options))
        }

        // A second process of this binary runs from its own link, so the
        // two do not take screen capture from each other (carnet#58).
        ExecutablePathIsolation.isolateIfShared()

        // Each build keeps Vision's compiled text model in its own cache
        // folder, so another build's read never evicts it (carnet#128).
        VisionModelCacheIsolation.isolate()

        // The binary a stuck text recognizer re-runs to read in a fresh process.
        FreshProcessTextReader.executablePath = Bundle.main.executablePath

        // Parse CLI flags. `--debug` is global: the server and every
        // subcommand honor it, so it is removed before a subcommand parses.
        // MIRROIR_DEBUG turns it on for a host that cannot add arguments.
        DebugLog.enabled = DebugLog.isRequested(arguments: CommandLine.arguments)

        // A subcommand, the usage text or a refusal ends the process here: only
        // a command line that asks for the server goes on to start it.
        let serverArguments: [String]
        switch CLIDispatch.route(Array(CommandLine.arguments.dropFirst())) {
        case .subcommand(let command, let arguments):
            Darwin.exit(CLIDispatch.execute(command, arguments))
        case .help:
            fputs(CLIDispatch.usage + "\n", stderr)
            Darwin.exit(0)
        case .version:
            print("mirroir-mcp \(MirroirVersion.current)")
            Darwin.exit(0)
        case .refused(let message):
            fputs("Error: \(message)\n", stderr)
            Darwin.exit(CLIDispatch.usageExitCode)
        case .server(let arguments):
            serverArguments = arguments
        }
        let (server, _) = startServer(
            skipPermissions: PermissionPolicy.parseSkipPermissions(from: serverArguments),
            transport: .stdio)

        // Start the MCP server loop
        server.run()

        // stdin closed: the client is gone and nothing can end a held input.
        HeldInputReleaseOnExit.releaseAll(reason: "client disconnected", session: .shared,
                                          interruption: .shared)

        // Shutdown embedded embacle runtime if it was initialized
        if AgentTransport.embeddedRunnerEnabled {
            EmbacleFFI.shutdown()
        }
    }

    /// Everything a server needs before its first request, whatever carries
    /// the requests: the permission policy, the log, the agent runtime, the
    /// targets, the tools, and the release of held input on every way out.
    /// Returns the server and the targets it drives.
    static func startServer(skipPermissions: Bool, transport: MCPTransport, extensions: [String] = [],
                            configOverrides: [String: String] = [:]) -> (server: MCPServer, registry: TargetRegistry) {
        DebugLog.start()
        DebugLog.persist("startup", "version: \(MirroirVersion.current)")
        if DebugLog.enabled {
            DebugLog.persist("startup", "Debug logging enabled (--debug or MIRROIR_DEBUG)")
        }
        let permissions = PermissionFile()
        let atStart = permissions.current()
        let config = atStart.config
        let policy = PermissionPolicy(skipPermissions: skipPermissions, config: config,
                                      fileSource: { permissions.current() },
                                      ownerAllowed: { AppApprovals.allows($0) },
                                      settingsNames: SystemPhrases.live.settingsNames)
        if let problem = atStart.problem {
            DebugLog.persist("startup", "WARNING: \(problem)")
        }

        // Log startup info to stderr and the log file (always persisted)
        if skipPermissions {
            DebugLog.persist("startup", "Permission mode: all tools enabled (--dangerously-skip-permissions)")
        } else if let cfg = config {
            DebugLog.persist("startup", "Permission mode: config-based (\(PermissionPolicy.configPath))")
            DebugLog.persist("startup", "  allow: \(cfg.allow ?? [])")
            DebugLog.persist("startup", "  deny: \(cfg.deny ?? [])")
            DebugLog.persist("startup", "  blockedApps: \(cfg.blockedApps ?? [])")
            DebugLog.persist("startup", "  askApps: \(cfg.askApps ?? [])")
        } else {
            DebugLog.persist("startup", "Permission mode: fail-closed (readonly tools only)")
        }

        // Log denied and hidden tools so silent exclusions are visible
        let deniedTools = PermissionPolicy.mutatingTools.filter { tool in
            if case .denied = policy.checkTool(tool) { return true }
            return false
        }.sorted()
        let hiddenTools = PermissionPolicy.mutatingTools.filter { tool in
            !policy.isToolVisible(tool)
        }.sorted()

        if !deniedTools.isEmpty {
            DebugLog.persist("startup", "WARNING: denied tools: \(deniedTools)")
        }
        if !hiddenTools.isEmpty {
            DebugLog.persist("startup", "WARNING: hidden from tools/list: \(hiddenTools)")
        }

        // Log full effective configuration, with the values a command line set
        DebugLog.persist("config",
                         "Effective configuration:\n\(EnvConfig.formattedConfigDump(overrides: configOverrides))")

        // Auto-initialize embedded embacle when the Rust FFI is linked.
        // Set agentTransport to "http" in settings.json to force HTTP even when linked.
        // The runtime serves only requests `AgentTransport` routes to it.
        if AgentTransport.embeddedRunnerEnabled {
            guard EmbacleFFI.initialize() else {
                fputs("Error: Failed to initialize embedded embacle runtime\n", stderr)
                Darwin.exit(1)
            }
            let agentRoute = AIAgentRegistry.resolveConfigured()
                .map { "agent '\($0.name)' -> \($0.transport())" } ?? "no agent resolved"
            DebugLog.persist("startup", "Agent transport: embedded (Rust FFI) available; \(agentRoute)")
        } else if EmbacleFFI.isAvailable {
            DebugLog.persist("startup", "Agent transport: HTTP (embedded available but overridden)")
        } else {
            DebugLog.persist("startup", "Agent transport: HTTP")
        }

        let registry = TargetAssembly.registry(launchPolicy: policy)
        let server = MCPServer(policy: policy, transport: transport, extensions: extensions,
                               approvals: AppApprovals(asking: AppAskClient()))

        // Log active targets
        let targetNames = registry.allTargetNames
        DebugLog.persist("startup", "Targets: \(targetNames) (active: \(registry.activeTargetName))")

        registerTools(server: server, registry: registry, policy: policy)
        // Set here, not in registerTools, so tests that register the tools
        // never read this Mac's grants into their replies.
        server.setInputGrants { InputGrantCheck.missing() }
        warmUpTextRecognition()

        // A touch, key, button or gesture left held would break input for the
        // whole Mac, so every way out of the server releases it.
        HeldInputReleaseOnExit.install()
        return (server, registry)
    }

    /// Read a known word once, in the background, as the server starts. On
    /// macOS 27 the first read by a new build compiles Vision's text model,
    /// which takes close to a minute; done here, that compile usually ends
    /// before the agent's first screen read instead of during it. `tracker`
    /// knows while it runs, so `serve` can hold agent calls off its loop.
    @discardableResult
    static func warmUpTextRecognition(
        using makeRecognizer: @escaping @Sendable () -> any TextRecognizing = { TargetAssembly.textRecognizer() },
        report: @escaping @Sendable (String) -> Void = { DebugLog.persist("startup", $0) },
        tracker: TextRecognitionWarmUp = .shared
    ) -> Thread {
        tracker.begin()
        let warmUp = Thread {
            defer { tracker.finish() }
            switch TextRecognitionSelfTest.run(using: makeRecognizer()) {
            case .passed(let milliseconds):
                report("OCR warm-up read the probe in \(milliseconds) ms")
            case .failed(let reason):
                report("OCR warm-up failed: \(reason)")
            }
        }
        warmUp.name = "mirroir-mcp OCR warm-up"
        warmUp.qualityOfService = .utility
        warmUp.start()
        return warmUp
    }
}
