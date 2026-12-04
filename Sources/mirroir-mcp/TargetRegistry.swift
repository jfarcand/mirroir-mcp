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
// ABOUTME: Multi-target registry that tracks all configured window targets.
// ABOUTME: Maintains an active target and resolves per-call target overrides.

import Foundation
import HelperLib
import os

/// All subsystems needed to interact with a single target. Conforms to `Target`
/// so callers can use the capability-composition API (`ctx.profile.X`,
/// `ctx.backtracker.tapBack(...)`) without threading through a separate type.
struct TargetContext: Target, Sendable {
    let name: String
    /// Config-type string from `targets.json` ("iphone-mirroring" / "macos-app"),
    /// kept for telemetry and display. All runtime behavior should query
    /// `profile.*` instead of comparing this string.
    let targetType: String
    let bundleID: String?
    let profile: TargetProfile
    let bridge: any WindowBridging
    let input: any InputProviding
    let capture: any ScreenCapturing
    let describer: any ScreenDescribing
    let ocrDescriber: any ScreenDescribing
    let recorder: any ScreenRecording
    let backtracker: any Backtracking
    let lifecycle: any AppLifecycleHandling

    /// Canonical initializer: callers provide every capability explicitly.
    init(
        name: String,
        targetType: String,
        bundleID: String?,
        profile: TargetProfile,
        bridge: any WindowBridging,
        input: any InputProviding,
        capture: any ScreenCapturing,
        describer: any ScreenDescribing,
        ocrDescriber: any ScreenDescribing,
        recorder: any ScreenRecording,
        backtracker: any Backtracking,
        lifecycle: any AppLifecycleHandling
    ) {
        self.name = name
        self.targetType = targetType
        self.bundleID = bundleID
        self.profile = profile
        self.bridge = bridge
        self.input = input
        self.capture = capture
        self.describer = describer
        self.ocrDescriber = ocrDescriber
        self.recorder = recorder
        self.backtracker = backtracker
        self.lifecycle = lifecycle
    }

    /// Legacy initializer for existing call sites (tests and targets constructed
    /// outside the `TargetKind` registry). Infers `profile`, `backtracker`, and
    /// `lifecycle` from the `targetType` string by asking `TargetKind` for the
    /// matching profile. New code should use the canonical initializer or the
    /// per-target `build()` factories directly. `ocrDescriber` is the
    /// `describer` itself unless the caller supplies a separate one.
    init(
        name: String,
        targetType: String,
        bundleID: String?,
        bridge: any WindowBridging,
        input: any InputProviding,
        capture: any ScreenCapturing,
        describer: any ScreenDescribing,
        ocrDescriber: (any ScreenDescribing)? = nil,
        recorder: any ScreenRecording
    ) {
        let profile = TargetKind.profile(for: targetType)
        let backtracker: any Backtracking = profile.coordinateSystem == .mobile
            ? OCRChevronBacktracker()
            : KeyboardShortcutBacktracker.cmdBracket
        let lifecycle: any AppLifecycleHandling = profile.coordinateSystem == .mobile
            ? MirroringAppLifecycle()
            : MacOSAppLifecycle()
        self.init(
            name: name, targetType: targetType, bundleID: bundleID,
            profile: profile, bridge: bridge, input: input,
            capture: capture, describer: describer,
            ocrDescriber: ocrDescriber ?? describer, recorder: recorder,
            backtracker: backtracker, lifecycle: lifecycle
        )
    }
}

/// Registry of all configured targets with an active-target model.
///
/// Thread-safe: the active target name is protected by an unfair lock.
/// The targets dictionary is immutable after construction.
final class TargetRegistry: @unchecked Sendable {
    private let targets: [String: TargetContext]
    private let lock = OSAllocatedUnfairLock(initialState: "")
    /// Other Macs' serves (carnet#102), by target name. Immutable after construction.
    let remotes: [String: RemoteTarget]
    /// The remote target `switch_target` made active, if any. Local tools keep using the
    /// active local target, so `resolve()` never answers with a remote one.
    private let activeRemote = OSAllocatedUnfairLock(initialState: String?.none)

    init(targets: [String: TargetContext], defaultName: String, remotes: [String: RemoteTarget] = [:]) {
        self.remotes = remotes
        precondition(!targets.isEmpty, "TargetRegistry requires at least one target")
        precondition(
            targets[defaultName] != nil,
            "TargetRegistry default '\(defaultName)' not found in targets: \(targets.keys.sorted())"
        )
        self.targets = targets
        self.lock.withLock { $0 = defaultName }
    }

    /// Resolve a target by name. If name is nil, returns the active target.
    func resolve(_ name: String? = nil) -> TargetContext? {
        let resolved = name ?? lock.withLock { $0 }
        return targets[resolved]
    }

    /// Switch the active target, local or remote. Returns false if the name is unknown.
    func switchActive(to name: String) -> Bool {
        if remotes[name] != nil {
            activeRemote.withLock { $0 = name }
            return true
        }
        guard targets[name] != nil else { return false }
        lock.withLock { $0 = name }
        activeRemote.withLock { $0 = nil }
        return true
    }

    /// The name of the active remote target, or nil while a local one is active.
    var activeRemoteName: String? { activeRemote.withLock { $0 } }

    /// The remote target a call of `tool` with `arguments` goes to: the one its `target`
    /// names, or the active remote one when it names none. Nil for a local target, and
    /// for a tool that only reads or writes files on this Mac.
    func remoteTarget(tool: String, arguments: [String: JSONValue]) -> RemoteTarget? {
        guard !RemoteTarget.localTools.contains(tool) else { return nil }
        if let named = arguments["target"]?.asString() {
            return remotes[named]
        }
        return activeRemoteName.flatMap { remotes[$0] }
    }

    /// The currently active target context.
    var activeTarget: TargetContext {
        let name = lock.withLock { $0 }
        // The active target name is always valid — set only via switchActive
        // which guards against unknown names, or via init which is caller-validated.
        return targets[name]!  // swiftlint:disable:this force_unwrapping
    }

    /// Name of the currently active target.
    var activeTargetName: String {
        lock.withLock { $0 }
    }

    /// All configured targets.
    var allTargets: [TargetContext] {
        targets.values.sorted { $0.name < $1.name }
    }

    /// All configured target names, local and remote.
    var allTargetNames: [String] {
        (Array(targets.keys) + Array(remotes.keys)).sorted()
    }

    /// Number of configured targets.
    var count: Int {
        targets.count
    }

    /// Resolve a target from MCP tool args: the target, or the error result
    /// the tool returns when there is none by that name.
    func resolveForTool(_ args: [String: JSONValue]) -> TargetResolution {
        if let ctx = resolve(args["target"]?.asString()) {
            return .resolved(ctx)
        }
        return .refused(.error("Unknown target '\(args["target"]?.asString() ?? "")'"))
    }

    /// Resolve a target for a tool that exists only on some targets. A target
    /// that lacks `operation` gets the refusal as its error, before the
    /// handler sends anything.
    func resolveForTool(
        _ args: [String: JSONValue], requiring operation: TargetOperation
    ) -> TargetResolution {
        let resolution = resolveForTool(args)
        guard let ctx = resolution.context else { return resolution }
        if let refusal = refusal(of: operation, on: ctx.profile, named: ctx.name) {
            return .refused(.error(refusal))
        }
        return resolution
    }

    /// Why `operation` is refused on a target with `profile`, naming the
    /// configured targets that have it; nil when the target has it.
    func refusal(of operation: TargetOperation, on profile: TargetProfile, named name: String) -> String? {
        profile.refusal(
            of: operation, targetName: name,
            supportedOn: allTargets.filter { $0.profile.supports(operation) }.map(\.name))
    }
}

/// A tool's target, or the error result it returns instead.
enum TargetResolution {
    case resolved(TargetContext)
    case refused(MCPToolResult)

    /// The target, when there is one.
    var context: TargetContext? {
        if case .resolved(let ctx) = self { return ctx }
        return nil
    }
}
