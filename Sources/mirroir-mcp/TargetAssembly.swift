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
// ABOUTME: Assembles the targets the server and the CLI drive: the registry from targets.json, each target's text
// ABOUTME: recognizer and describers, from the ocrBackend and screenDescriberMode settings parsed once into enums.

import Foundation
import HelperLib

/// The `ocrBackend` setting.
enum OCRBackend: String, CaseIterable {
    case auto, vision, yolo

    /// The configured backend; an unknown value is logged and read as `auto`.
    static func configured(_ value: String = EnvConfig.ocrBackend) -> OCRBackend {
        SettingChoice.parse(value, key: "ocrBackend", default: .auto)
    }
}

/// The `screenDescriberMode` setting.
enum ScreenDescriberMode: String, CaseIterable {
    case ocr, vision

    /// The configured mode; an unknown value is logged and read as `ocr`.
    static func configured(_ value: String = EnvConfig.screenDescriberMode) -> ScreenDescriberMode {
        SettingChoice.parse(value, key: "screenDescriberMode", default: .ocr)
    }
}

/// Reads a string setting as one of an enum's values.
enum SettingChoice {
    /// `value` as a `Choice`, or `fallback` with a startup log line naming the accepted values.
    static func parse<Choice: RawRepresentable & CaseIterable>(
        _ value: String, key: String, default fallback: Choice
    ) -> Choice where Choice.RawValue == String {
        if let choice = Choice(rawValue: value.lowercased()) { return choice }
        let accepted = Choice.allCases.map(\.rawValue).joined(separator: ", ")
        DebugLog.persist("startup", "\(key) '\(value)' is not one of \(accepted): using \(fallback.rawValue)")
        return fallback
    }
}

/// Builds the target registry and each target's recognizers and describers.
enum TargetAssembly {

    /// Build a TargetRegistry from targets.json or fall back to a single iPhone
    /// target. `launchPolicy` is what `launch_app` checks the app it opens
    /// against; nil for the CLI's own replays, which apply no policy.
    static func registry(launchPolicy: PermissionPolicy?) -> TargetRegistry {
        if let file = TargetConfigLoader.load(), !file.targets.isEmpty {
            return multiTargetRegistry(configs: file.targets,
                                            defaultName: file.defaultTarget, launchPolicy: launchPolicy)
        }

        // Single-target fallback: no config file → default iPhone-Mirroring target.
        let ctx = IPhoneMirroringTarget.build(config: nil, launchPolicy: launchPolicy)
        return TargetRegistry(targets: ["iphone": ctx], defaultName: "iphone")
    }

    /// Build a TargetRegistry from multiple target configurations. Dispatches
    /// each entry to its self-contained target module via `TargetKind`.
    private static func multiTargetRegistry(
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

    /// Build the text recognizer `ocrBackend` names:
    ///
    /// - `auto` (default): Vision OCR, merged with YOLO element detection when a model is installed
    /// - `vision`: Apple Vision OCR only
    /// - `yolo`: YOLO CoreML element detection only (Vision OCR when no model is available)
    static func textRecognizer() -> any TextRecognizing {
        switch OCRBackend.configured() {
        case .auto:
            guard let modelURL = ModelDownloadManager.resolveModelURL() else {
                DebugLog.persist("startup",
                    "OCR: no YOLO model found, using Vision OCR only. "
                    + "Install a .mlmodelc in \(ModelDownloadManager.modelsDirectory) "
                    + "or set yoloModelPath to enable element detection.")
                return AppleVisionTextRecognizer()
            }
            DebugLog.persist("startup", "OCR: YOLO model found, using Vision + YOLO")
            return CompositeTextRecognizer(backends: [
                AppleVisionTextRecognizer(),
                CoreMLElementDetector(modelURL: modelURL,
                                      confidenceThreshold: EnvConfig.yoloConfidenceThreshold),
            ])
        case .yolo:
            guard let modelURL = ModelDownloadManager.resolveModelURL() else {
                DebugLog.persist("startup", "YOLO model unavailable, falling back to Vision OCR")
                return AppleVisionTextRecognizer()
            }
            return CoreMLElementDetector(modelURL: modelURL,
                                         confidenceThreshold: EnvConfig.yoloConfidenceThreshold)
        case .vision:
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

    /// Build a target's describers from `screenDescriberMode`. `ocr` (default)
    /// is local Vision OCR + YOLO: the vision path has a known Y-coordinate
    /// bias that places bottom-of-screen elements too high. `vision` answers
    /// `describe_screen` through the AI vision model of the configured agent;
    /// the `ocr` describer stays local either way.
    static func describers(
        bridge: any WindowBridging,
        capture: any ScreenCapturing,
        isMobile: Bool
    ) -> TargetDescribers {
        let ocr = ScreenDescriber(
            bridge: bridge, capture: capture,
            textRecognizer: textRecognizer(), isMobile: isMobile
        )
        let useVision = ScreenDescriberMode.configured() == .vision

        if useVision {
            let agentName = EnvConfig.agent.isEmpty ? "embacle" : EnvConfig.agent
            if let agentConfig = AIAgentRegistry.resolve(name: agentName) {
                DebugLog.persist("startup", "Screen describer: vision (agent=\(agentName))")
                let vision = VisionScreenDescriber(
                    bridge: bridge, capture: capture,
                    localDescriber: ocr, agentConfig: agentConfig
                )
                return TargetDescribers(describer: vision, ocr: ocr)
            }
            DebugLog.persist("startup",
                "Screen describer: vision requested but agent '\(agentName)' not found, using OCR")
        }
        return TargetDescribers(describer: ocr, ocr: ocr)
    }
}
