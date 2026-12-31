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
// ABOUTME: Maintains an active target per caller and resolves per-call target overrides.

import Foundation
import HelperLib
import os

/// All subsystems needed to interact with a single target. Conforms to `Target`
/// so callers can use the capability-composition API (`ctx.profile.X`,
/// `ctx.backtracker.tapBack(...)`) without threading through a separate type.
struct TargetContext: Target, Sendable {
    let name: String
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
}

/// Registry of all configured targets with an active-target model.
///
/// Each caller has an active target of its own: the one it switched to, or
/// the configured default. A client that switches sends no other client's
/// next tap to another window.
///
/// Thread-safe: the active targets are protected by an unfair lock.
/// The targets dictionary is immutable after construction.
final class TargetRegistry: @unchecked Sendable {
    /// What a caller's calls act on when they name no target. Local tools
    /// keep using the local target while a remote one is active, so
    /// `resolve()` never answers with a remote one.
    private struct Active {
        var local: String
        /// The remote target `switch_target` made active, if any.
        var remote: String?
    }

    private struct State {
        /// The callers that switched. Never dropped, a withdrawn grant's
        /// included: a tap of its that still waits its turn would land on
        /// another window. Only a grant the owner approved adds one, a name long.
        var active: [ToolCaller: Active] = [:]
        /// The local target the viewer shows: the last one any caller switched to.
        var shown: String
    }

    private let targets: [String: TargetContext]
    /// Where a caller that never switched is.
    private let initial: Active
    private let state: OSAllocatedUnfairLock<State>
    /// Other Macs' serves (carnet#102), by target name. Immutable after construction.
    let remotes: [String: RemoteTarget]
    /// Whose recording each target's recorder holds.
    let recordings = RecordingClaims()

    /// - Parameter defaultRemote: the remote target every caller starts on, when
    ///   targets.json makes one the default.
    init(targets: [String: TargetContext], defaultName: String, remotes: [String: RemoteTarget] = [:],
         defaultRemote: String? = nil) {
        self.remotes = remotes
        precondition(!targets.isEmpty, "TargetRegistry requires at least one target")
        precondition(
            targets[defaultName] != nil,
            "TargetRegistry default '\(defaultName)' not found in targets: \(targets.keys.sorted())"
        )
        self.targets = targets
        initial = Active(local: defaultName, remote: defaultRemote.flatMap { remotes[$0]?.name })
        state = OSAllocatedUnfairLock(initialState: State(shown: defaultName))
    }

    /// What the caller of the running tool call acts on. The viewer acts on
    /// the window it shows.
    private var active: Active {
        let caller = ToolCaller.current
        return state.withLock {
            caller == .viewer ? Active(local: $0.shown, remote: nil) : $0.active[caller] ?? initial
        }
    }

    /// Resolve a target by name. If name is nil, returns the caller's active target.
    func resolve(_ name: String? = nil) -> TargetContext? {
        targets[name ?? active.local]
    }

    /// Switch the caller's active target, local or remote. Returns false if the name is unknown.
    func switchActive(to name: String) -> Bool {
        let caller = ToolCaller.current
        if remotes[name] != nil {
            state.withLock { $0.active[caller, default: initial].remote = name }
            return true
        }
        guard targets[name] != nil else { return false }
        state.withLock {
            $0.active[caller] = Active(local: name, remote: nil)
            $0.shown = name
        }
        return true
    }

    /// The name of the caller's active remote target, or nil while a local one is active.
    var activeRemoteName: String? { active.remote }

    /// The local target the viewer shows: the last one any caller switched to.
    var shownTarget: TargetContext {
        let name = state.withLock { $0.shown }
        return targets[name]!  // swiftlint:disable:this force_unwrapping
    }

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

    /// The caller's active target context.
    var activeTarget: TargetContext {
        // The active target name is always valid — set only via switchActive
        // which guards against unknown names, or via init which is caller-validated.
        return targets[active.local]!  // swiftlint:disable:this force_unwrapping
    }

    /// Name of the caller's active target.
    var activeTargetName: String { active.local }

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
            if let refusal = refusal(ofUsing: ctx) {
                return .refused(.error(refusal))
            }
            return .resolved(ctx)
        }
        return .refused(.error("Unknown target '\(args["target"]?.asString() ?? "")'"))
    }

    /// Why the running call may not act on `target` or see it, or nil.
    func refusal(ofUsing target: TargetContext) -> String? {
        target.profile.name == IPhoneMirroringTarget.configTypeName ? nil : Self.otherTargetRefusal(target.name)
    }

    /// Why the running call may not act on `name`, which is not this Mac's iPhone, or nil. The rules an
    /// owner gives a connected app are about the iPhone; only one that may do everything goes further.
    static func otherTargetRefusal(_ name: String) -> String? {
        guard let rules = CallerScope.rules?(), rules.level != .everything else { return nil }
        return "The target '\(name)' was refused: the iPhone's owner allowed this app on this Mac's iPhone only. "
            + AgentInstruction.ownerChangesAccess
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
