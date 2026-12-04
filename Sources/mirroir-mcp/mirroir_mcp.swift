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

        // A second process of this binary runs from its own link, so the
        // two do not take screen capture from each other (carnet#58).
        ExecutablePathIsolation.isolateIfShared()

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
    static func startServer(skipPermissions: Bool, transport: MCPTransport,
                            extensions: [String] = []) -> (server: MCPServer, registry: TargetRegistry) {
        DebugLog.start()
        DebugLog.persist("startup", "version: \(MirroirVersion.current)")
        if DebugLog.enabled {
            DebugLog.persist("startup", "Debug logging enabled (--debug or MIRROIR_DEBUG)")
        }
        let config = PermissionPolicy.loadConfig()
        let policy = PermissionPolicy(skipPermissions: skipPermissions, config: config)

        // Log startup info to stderr and the log file (always persisted)
        if skipPermissions {
            DebugLog.persist("startup", "Permission mode: all tools enabled (--dangerously-skip-permissions)")
        } else if let cfg = config {
            DebugLog.persist("startup", "Permission mode: config-based (\(PermissionPolicy.configPath))")
            DebugLog.persist("startup", "  allow: \(cfg.allow ?? [])")
            DebugLog.persist("startup", "  deny: \(cfg.deny ?? [])")
            DebugLog.persist("startup", "  blockedApps: \(cfg.blockedApps ?? [])")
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

        // Log full effective configuration
        DebugLog.persist("config", "Effective configuration:\n\(EnvConfig.formattedConfigDump())")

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

        let registry = buildTargetRegistry(launchPolicy: policy)
        let server = MCPServer(policy: policy, transport: transport, extensions: extensions)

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
        using makeRecognizer: @escaping @Sendable () -> any TextRecognizing = { buildTextRecognizer() },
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

    /// Build a TargetRegistry from targets.json or fall back to a single iPhone
    /// target. `launchPolicy` is what `launch_app` checks the app it opens
    /// against; nil for the CLI's own replays, which apply no policy.
    static func buildTargetRegistry(launchPolicy: PermissionPolicy?) -> TargetRegistry {
        if let file = TargetConfigLoader.load(), !file.targets.isEmpty {
            return buildMultiTargetRegistry(configs: file.targets,
                                            defaultName: file.defaultTarget, launchPolicy: launchPolicy)
        }

        // Single-target fallback: no config file → default iPhone-Mirroring target.
        let ctx = IPhoneMirroringTarget.build(config: nil, launchPolicy: launchPolicy)
        return TargetRegistry(targets: ["iphone": ctx], defaultName: "iphone")
    }

    /// Build a TargetRegistry from multiple target configurations. Dispatches
    /// each entry to its self-contained target module via `TargetKind`.
    private static func buildMultiTargetRegistry(
        configs: [String: TargetConfig],
        defaultName: String?,
        launchPolicy: PermissionPolicy?
    ) -> TargetRegistry {
        var targets = [String: TargetContext]()
        var remotes = [String: RemoteTarget]()

        for (name, config) in configs {
            if config.type == RemoteTarget.configTypeName {
                switch RemoteTarget.make(config: config, name: name) {
                case .success(let remote):
                    remotes[name] = remote
                case .failure(let error):
                    let message = "target '\(name)' is skipped: \(error.message)"
                    DebugLog.persist("TargetRegistry", message)
                    fputs("mirroir-mcp: \(message)\n", stderr)
                }
                continue
            }
            guard let ctx = TargetKind.build(config: config, name: name, launchPolicy: launchPolicy) else {
                let message = TargetKind.unknownTypeMessage(type: config.type, name: name)
                DebugLog.persist("TargetRegistry", message)
                fputs("mirroir-mcp: \(message)\n", stderr)
                continue
            }
            targets[name] = ctx
        }

        // Remote targets need a local one beside them: the default iPhone.
        if targets.isEmpty {
            targets["iphone"] = IPhoneMirroringTarget.build(config: nil, launchPolicy: launchPolicy)
        }

        // Resolve default: use specified default if it exists, otherwise first alphabetical.
        let sortedNames = targets.keys.sorted()
        let resolvedDefault: String
        if let specified = defaultName, targets[specified] != nil {
            resolvedDefault = specified
        } else {
            if let specified = defaultName, remotes[specified] == nil {
                DebugLog.log("TargetRegistry",
                    "Configured default '\(specified)' not found in targets \(sortedNames), "
                    + "falling back to '\(sortedNames.first ?? "")'")
            }
            resolvedDefault = sortedNames.first!  // Safe: configs was checked !isEmpty above
        }
        let registry = TargetRegistry(targets: targets, defaultName: resolvedDefault, remotes: remotes)
        if let specified = defaultName, remotes[specified] != nil {
            _ = registry.switchActive(to: specified)
        }
        return registry
    }

    /// Build the appropriate TextRecognizing backend based on configuration.
    ///
    /// - `"auto"` (default): Use both backends if a YOLO model is installed, vision only otherwise
    /// - `"vision"`: Apple Vision OCR only
    /// - `"yolo"`: YOLO CoreML element detection only (falls back to Vision if model unavailable)
    /// - `"both"`: Merge results from both backends
    static func buildTextRecognizer() -> any TextRecognizing {
        let backend = EnvConfig.ocrBackend

        switch backend {
        case "auto":
            if let modelURL = ModelDownloadManager.resolveModelURL() {
                DebugLog.persist("startup",
                    "OCR: auto-detected YOLO model, using Vision + YOLO")
                return CompositeTextRecognizer(backends: [
                    AppleVisionTextRecognizer(),
                    CoreMLElementDetector(
                        modelURL: modelURL,
                        confidenceThreshold: EnvConfig.yoloConfidenceThreshold
                    ),
                ])
            }
            DebugLog.persist("startup",
                "OCR: no YOLO model found, using Vision OCR only. "
                + "Install a .mlmodelc in \(ModelDownloadManager.modelsDirectory) "
                + "or set yoloModelPath to enable element detection.")
            return AppleVisionTextRecognizer()

        case "yolo":
            guard let modelURL = ModelDownloadManager.resolveModelURL() else {
                DebugLog.persist("startup", "YOLO model unavailable, falling back to Vision OCR")
                return AppleVisionTextRecognizer()
            }
            return CoreMLElementDetector(
                modelURL: modelURL,
                confidenceThreshold: EnvConfig.yoloConfidenceThreshold
            )

        case "both":
            var backends: [any TextRecognizing] = [AppleVisionTextRecognizer()]
            if let modelURL = ModelDownloadManager.resolveModelURL() {
                backends.append(CoreMLElementDetector(
                    modelURL: modelURL,
                    confidenceThreshold: EnvConfig.yoloConfidenceThreshold
                ))
            } else {
                DebugLog.persist("startup", "YOLO model unavailable, using Vision OCR only")
            }
            if backends.count == 1 {
                return backends[0]
            }
            return CompositeTextRecognizer(backends: backends)

        default:
            return AppleVisionTextRecognizer()
        }
    }

    /// The two describers a target carries: the one `describe_screen` answers
    /// with, and the local OCR one server-internal checks use.
    struct TargetDescribers {
        /// Client-facing describer: vision when configured, otherwise `ocr`.
        let describer: any ScreenDescribing
        /// Local OCR describer, the same instance as `describer` when vision is off.
        let ocr: any ScreenDescribing
    }

    /// Build a target's describers based on configuration.
    /// "auto" (default) resolves to "ocr" for reliable coordinate accuracy.
    /// "vision" uses VisionScreenDescriber (AI vision model via configured agent)
    /// for the client-facing describer only; the `ocr` describer stays local.
    /// "ocr" forces local Vision OCR + YOLO regardless of embacle availability.
    static func buildDescribers(
        bridge: any WindowBridging,
        capture: any ScreenCapturing,
        isMobile: Bool
    ) -> TargetDescribers {
        let ocr = ScreenDescriber(
            bridge: bridge, capture: capture,
            textRecognizer: buildTextRecognizer(), isMobile: isMobile
        )
        let mode = EnvConfig.screenDescriberMode
        let useVision: Bool
        switch mode {
        case "vision":
            useVision = true
        case "auto":
            // Default to OCR — the vision path has known Y-coordinate bias
            // where bottom-of-screen elements are placed too high. Users who
            // want vision can set screenDescriberMode to "vision" explicitly.
            useVision = false
        default:
            useVision = false
        }

        if useVision {
            let agentName = EnvConfig.agent.isEmpty ? "embacle" : EnvConfig.agent
            if let agentConfig = AIAgentRegistry.resolve(name: agentName) {
                let resolvedFrom = "vision"
                DebugLog.persist("startup",
                    "Screen describer: \(resolvedFrom) (agent=\(agentName))")
                let vision = VisionScreenDescriber(
                    bridge: bridge, capture: capture,
                    localDescriber: ocr, agentConfig: agentConfig
                )
                return TargetDescribers(describer: vision, ocr: ocr)
            }
            DebugLog.persist("startup",
                "Screen describer: vision requested but agent '\(EnvConfig.agent.isEmpty ? "embacle" : EnvConfig.agent)' not found, falling back to OCR")
        }
        return TargetDescribers(describer: ocr, ocr: ocr)
    }
}

