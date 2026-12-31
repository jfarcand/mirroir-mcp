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
// ABOUTME: Fail-closed permission engine for MCP tool access control.
// ABOUTME: Gates mutating tools behind explicit opt-in via CLI flags or JSON config file.

import Foundation

/// Result of a permission check for a tool or app launch.
public enum PermissionDecision: Sendable, Equatable {
    case allowed
    case denied(reason: String)
}

/// Per-app tool rules layered on top of the global `allow` / `deny` lists.
/// Evaluated by `PermissionPolicy.checkTool(_:forApp:)` during exploration of
/// a specific app. Both fields are case-insensitive.
public struct AppToolRules: Codable, Sendable {
    /// Tools explicitly allowed for this app, even if the global rules would deny them.
    public var allow: [String]?
    /// Tools denied for this app, overriding the global allow list. Useful for
    /// locking down typing or URL opening while exploring a sensitive app.
    public var deny: [String]?

    public init(allow: [String]? = nil, deny: [String]? = nil) {
        self.allow = allow
        self.deny = deny
    }
}

/// Driving mode: the phone is on CarPlay and someone is driving with it.
/// Only the user switches it on, in `permissions.json`: the Mac cannot see
/// CarPlay, and the mirror shows the phone's own screen, never the car's.
/// While it is on, only the apps `allowedApps` names open, and each input
/// first reads the phone's screen and is refused when it shows navigation.
public struct DrivingRules: Codable, Sendable, Equatable {
    /// Whether driving mode is on.
    public var on: Bool
    /// The apps that may open while driving (case-insensitive). None when absent.
    public var allowedApps: [String]?

    public init(on: Bool, allowedApps: [String]? = nil) {
        self.on = on
        self.allowedApps = allowedApps
    }
}

/// JSON-decodable permission configuration loaded from ~/.mirroir-mcp/permissions.json.
/// The loader checks project-local (<cwd>/.mirroir-mcp/) first, then global (~/.mirroir-mcp/).
public struct PermissionConfig: Codable, Sendable {
    /// Whitelist of mutating tools to allow (case-insensitive).
    public var allow: [String]?
    /// Blocklist of tools to deny, overrides allow (case-insensitive).
    public var deny: [String]?
    /// App names that launch_app should refuse to open (case-insensitive).
    public var blockedApps: [String]?
    /// App names that open only once the owner, asked on the Mac, allows it. `blockedApps` wins for an app in both.
    public var askApps: [String]?
    /// Element text patterns the explorer should never tap (case-insensitive containment).
    public var skipElements: [String]?
    /// Extra text patterns that make a skill step require confirmation before a
    /// run may execute it. Layered on top of
    /// `DestructiveStepDetector.builtInConfirmPatterns`, never replacing them —
    /// the built-ins are safety-critical. A pattern wrapped in slashes is a
    /// regular expression.
    public var confirmElements: [String]?
    /// Per-app tool rules. Keys are app display names (case-insensitive).
    /// When an app is being explored, its entry — if any — layers on top of the
    /// global `allow`/`deny` lists: per-app `deny` wins over global `allow`, and
    /// per-app `allow` opens tools that the global lists would close.
    public var perApp: [String: AppToolRules]?
    /// Driving mode. `PermissionPolicy` reads it from the file on every check,
    /// so switching it on or off needs no restart.
    public var driving: DrivingRules?

    public init(
        allow: [String]? = nil, deny: [String]? = nil,
        blockedApps: [String]? = nil, askApps: [String]? = nil, skipElements: [String]? = nil,
        confirmElements: [String]? = nil,
        perApp: [String: AppToolRules]? = nil,
        driving: DrivingRules? = nil
    ) {
        self.allow = allow
        self.deny = deny
        self.blockedApps = blockedApps
        self.askApps = askApps
        self.skipElements = skipElements
        self.confirmElements = confirmElements
        self.perApp = perApp
        self.driving = driving
    }
}

/// Controls which MCP tools are visible and callable based on CLI flags and config.
public struct PermissionPolicy: Sendable {
    /// When true, all tools are allowed regardless of config.
    public let skipPermissions: Bool
    /// Optional config loaded from disk.
    public let config: PermissionConfig?
    /// Reads the rules that apply without a restart (`blockedApps`,
    /// `skipElements`, `driving`) as they are now. The server gives it
    /// `PermissionFile`; by default it answers with `config`.
    public let fileSource: @Sendable () -> PermissionReading
    /// Reads the driving rules as they are now: by default from `fileSource`.
    public let drivingSource: @Sendable () -> DrivingRules?
    /// Whether the owner allowed an app of `askApps` for the call running now. By default none.
    public let ownerAllowed: @Sendable (String) -> Bool
    /// Reads the rules of the app whose call runs now; nil for the owner.
    public let callerSource: @Sendable () -> CallerRules?
    /// The Settings app's name in each language known, which a connected app's rules close by a switch of its own.
    public let settingsNames: [String]

    /// Base directory name for config files (both global and project-local).
    public static let configDirName = ".mirroir-mcp"

    /// Path to the global config directory.
    public static var globalConfigDir: String {
        ("~/" + configDirName as NSString).expandingTildeInPath
    }

    /// Path to the project-local config directory (relative to current working directory).
    public static var localConfigDir: String {
        FileManager.default.currentDirectoryPath + "/" + configDirName
    }

    /// Display path for error messages: the file whose rules apply, with tilde.
    public static var configPath: String { PermissionFile.pathInForce() }

    /// Tools that are always visible and allowed (observation-only, no side effects).
    public static let readonlyTools: Set<String> = ToolTraits.tools { $0.readOnly }

    /// Tools that mutate iPhone state and require explicit permission.
    public static let mutatingTools: Set<String> = ToolTraits.tools { !$0.readOnly }

    /// Mutating tools that only move around the iPhone's UI or mirroir's own
    /// session: they open, close or reveal screens, but never change data in an
    /// app or on the device. Every other mutating tool can: a tap or a typed
    /// line may delete, send or buy, depending on what is on screen.
    public static let nonDestructiveTools: Set<String> = ToolTraits.tools { !$0.readOnly && !$0.destructive }

    /// Mutating tools that leave the same state however often they are called
    /// with the same arguments.
    public static let idempotentTools: Set<String> = ToolTraits.tools { !$0.readOnly && $0.idempotent }

    /// Tools that touch only files on this Mac, never the phone or another
    /// target: their world is closed (`openWorldHint: false`). Every other
    /// tool reads or drives a device the agent does not control alone.
    public static let closedWorldTools: Set<String> = ToolTraits.tools { $0.closedWorld }

    /// The MCP tool annotations for `name`, so a host can run observation
    /// without asking and ask before anything that changes the iPhone. A tool
    /// in neither set is annotated as destructive: an unknown tool is assumed
    /// to change something, and to act on the outside world. Every hint is
    /// written out, read-only tools included: a connector directory review
    /// flags a tool that leaves one to its default.
    public static func annotations(for name: String) -> [String: JSONValue] {
        let openWorld: JSONValue = .bool(!closedWorldTools.contains(name))
        if readonlyTools.contains(name) {
            return [
                "readOnlyHint": .bool(true),
                "destructiveHint": .bool(false),
                "idempotentHint": .bool(true),
                "openWorldHint": openWorld,
            ]
        }
        return [
            "readOnlyHint": .bool(false),
            "destructiveHint": .bool(!nonDestructiveTools.contains(name)),
            "idempotentHint": .bool(idempotentTools.contains(name)),
            "openWorldHint": openWorld,
        ]
    }

    public init(
        skipPermissions: Bool, config: PermissionConfig?,
        fileSource: (@Sendable () -> PermissionReading)? = nil,
        drivingSource: (@Sendable () -> DrivingRules?)? = nil,
        ownerAllowed: @escaping @Sendable (String) -> Bool = { _ in false },
        callerSource: @escaping @Sendable () -> CallerRules? = { CallerScope.rules?() },
        settingsNames: [String] = ["Settings"]
    ) {
        let read = fileSource ?? { PermissionReading(config: config) }
        self.skipPermissions = skipPermissions
        self.config = config
        self.fileSource = read
        self.drivingSource = drivingSource ?? { read().config?.driving }
        self.ownerAllowed = ownerAllowed
        self.callerSource = callerSource
        self.settingsNames = settingsNames
    }

    /// The driving rules while driving mode is on, nil otherwise. Neither
    /// `--dangerously-skip-permissions` nor any allow list turns it off.
    public var driving: DrivingRules? {
        guard let rules = drivingSource(), rules.on else { return nil }
        return rules
    }

    /// Whether `checkAppLaunch` can refuse any app right now, so a tap guard
    /// knows whether reading the screen for app icons is worth it.
    public var restrictsApps: Bool { ownerRestrictsApps || callerRules?.limitsApps == true }

    /// `restrictsApps` without the calling app's own rules, which `CallerInput` checks on every input.
    public var ownerRestrictsApps: Bool {
        let now = fileSource()
        return now.rulesUnknown || !(now.config?.blockedApps ?? []).isEmpty
            || !(now.config?.askApps ?? []).isEmpty || driving != nil
    }

    /// The element texts the owner keeps from being tapped, as listed now.
    public var skipElements: [String] { fileSource().config?.skipElements ?? [] }

    /// What the owner must know while `permissions.json` does not read: which rules apply. Nil when it reads.
    public var fileWarning: String? {
        let now = fileSource()
        guard let problem = now.problem else { return nil }
        return "Warning: \(problem). "
            + (now.rulesUnknown
                ? "No app is opened until it reads, and its skipElements are not applied. "
                : "The rules it held before still apply; a later edit does not. ")
            + AgentInstruction.waitForUser
    }

    /// Check whether a tool is allowed to execute.
    ///
    /// Logic:
    /// 0. What the calling app's own rules refuse is refused, whatever follows.
    /// 1. If skipPermissions is true, all tools are allowed.
    /// 2. If the tool is in the deny list, it is denied (deny overrides allow),
    ///    read-only tools included: an owner can switch off a tool that only reads.
    /// 3. Readonly tools are otherwise always allowed.
    /// 4. If the tool is in the allow list, it is allowed.
    /// 5. If an allow list exists but the tool is not in it, it is denied.
    /// 6. If no config or no allow list, mutating tools are denied (fail-closed).
    public func checkTool(_ toolName: String) -> PermissionDecision {
        if let refusal = callerDenial(tool: toolName) { return refusal }
        return checkOwnerRules(tool: toolName)
    }

    /// `checkTool` without the calling app's own rules: what this Mac allows at all.
    private func checkOwnerRules(tool toolName: String) -> PermissionDecision {
        let name = toolName.lowercased()

        if skipPermissions {
            return .allowed
        }

        if let denyList = config?.deny,
           denyList.contains(where: { $0.lowercased() == name }) {
            return .denied(reason:
                "Tool '\(toolName)' is blocked by deny list in permissions config. " +
                "Remove it from the deny list in \(Self.configPath) to allow it. "
                + AgentInstruction.userDecides)
        }

        if Self.readonlyTools.contains(where: { $0.lowercased() == name }) {
            return .allowed
        }

        if let allowList = config?.allow {
            if allowList.contains("*") {
                return .allowed
            }
            if allowList.contains(where: { $0.lowercased() == name }) {
                return .allowed
            }
            return .denied(reason:
                "Tool '\(toolName)' is not in the allow list. " +
                "Add it to the allow list in \(Self.configPath) or use --dangerously-skip-permissions. "
                + AgentInstruction.userDecides)
        }

        return .denied(reason:
            "Tool '\(toolName)' requires explicit permission. " +
            "Use --dangerously-skip-permissions or configure \(Self.configPath). "
            + AgentInstruction.userDecides)
    }

    /// Check a tool against global rules AND the per-app overrides (if any).
    /// Precedence, after the global `checkTool` decision is computed:
    ///   1. Per-app `deny` always wins (denies even a globally-allowed tool).
    ///   2. Per-app `allow` can open a tool that was globally denied.
    /// Readonly tools and `--dangerously-skip-permissions` behave exactly as in
    /// `checkTool` — per-app rules only affect mutating tools.
    public func checkTool(_ toolName: String, forApp appName: String) -> PermissionDecision {
        if let refusal = callerDenial(tool: toolName) { return refusal }
        let baseline = checkOwnerRules(tool: toolName)
        guard let rules = config?.perApp?[caseInsensitive: appName] else { return baseline }
        let name = toolName.lowercased()

        if let denyList = rules.deny,
           denyList.contains(where: { $0.lowercased() == name }) {
            return .denied(reason:
                "Tool '\(toolName)' is denied for app '\(appName)' by permissions.json perApp rules. "
                + "Remove it from perApp.\(appName).deny to allow it during this app's exploration. "
                + AgentInstruction.userDecides)
        }

        if case .denied = baseline,
           let allowList = rules.allow,
           allowList.contains(where: { $0.lowercased() == name }) {
            return .allowed
        }

        return baseline
    }

    /// Return the subset of `tools` that are denied for `appName` when per-app
    /// rules are taken into account. Used at exploration start to fail fast when
    /// the app's rules block something the explorer actually needs (e.g. `tap`).
    public func toolsDenied(
        for appName: String, requiredTools tools: [String]
    ) -> [String] {
        tools.filter {
            if case .denied = checkTool($0, forApp: appName) { return true }
            return false
        }
    }

    /// Check whether an app is allowed to be launched.
    public func checkAppLaunch(_ appName: String) -> PermissionDecision {
        callerDenial(app: appName) ?? checkOwnerRules(app: appName)
    }

    /// `checkAppLaunch` without the calling app's own rules. `set_network` asks this one of Settings:
    /// its own switch decides for a caller, not the caller's list of apps.
    public func checkOwnerRules(app appName: String) -> PermissionDecision {
        let now = fileSource()
        if now.rulesUnknown, let problem = now.problem {
            return .denied(reason:
                "App '\(appName)' was not opened: \(problem). The apps it blocks are not known until it reads. "
                + AgentInstruction.userDecides)
        }
        // Compared as the launchers match names, so no spelling of a listed app
        // they would still open slips past the lists.
        if let blockedApps = now.config?.blockedApps, AppNameKey.contains(blockedApps, appName) {
            return .denied(reason:
                "App '\(appName)' is blocked by permissions config. " +
                "Remove it from blockedApps in \(Self.configPath) to allow launching it. "
                + AgentInstruction.userDecides)
        }

        if let driving, !AppNameKey.contains(driving.allowedApps ?? [], appName) {
            let allowed = (driving.allowedApps ?? []).joined(separator: ", ")
            return .denied(reason:
                "App '\(appName)' does not open while driving: driving mode is on, and only "
                + (allowed.isEmpty ? "no app is" : "\(allowed) are") + " listed in driving.allowedApps. "
                + "Add it there, or turn driving mode off, in \(Self.configPath). "
                + AgentInstruction.userDecides)
        }

        return checkAskedApp(appName, in: now.config)
    }

    /// Whether a tool should appear in tools/list output.
    /// A tool is visible when it would be allowed: readonly tools unless the
    /// deny list names them, mutating tools only when permitted. The calling
    /// app's own rules hide nothing: a client keeps the list it read, so a tool
    /// hidden today would still be missing once the owner allows it.
    public func isToolVisible(_ toolName: String) -> Bool {
        if case .allowed = checkOwnerRules(tool: toolName) {
            return true
        }
        return false
    }

    /// Load permission config, checking project-local directory first then global.
    /// Returns nil if no file exists or is malformed (fail-closed defaults).
    public static func loadConfig() -> PermissionConfig? {
        let reading = PermissionFile().current()
        if let problem = reading.problem {
            fputs("Warning: \(problem)\n", stderr)
        }
        return reading.config
    }

    /// Returns the skill directories in resolution order (project-local first, then global).
    public static var skillDirs: [String] {
        [localConfigDir + "/skills", globalConfigDir + "/skills"]
    }

    /// Environment variable naming a mirroir-skills checkout. `mirroir-run`
    /// sets it on every `mirroir-mcp test` it spawns, whose working directory
    /// is the runner's scratch workspace, where no cwd-relative path resolves.
    public static let skillsCheckoutVariable = "MIRROIR_SKILLS"

    /// The mirroir-skills checkouts the pattern loaders read, in resolution
    /// order: `$MIRROIR_SKILLS` when set, the project-local then global skill
    /// directories, then a `mirroir-skills` sibling of the working directory.
    public static var skillsCheckouts: [String] {
        let environment = ProcessInfo.processInfo.environment[skillsCheckoutVariable]
            .flatMap { $0.isEmpty ? nil : $0 }
        let sibling = FileManager.default.currentDirectoryPath + "/../mirroir-skills"
        return [environment].compactMap { $0 } + skillDirs + [sibling]
    }

    /// Returns the agent profile directories in resolution order (project-local first, then global).
    public static var agentDirs: [String] {
        [localConfigDir + "/agents", globalConfigDir + "/agents"]
    }

    /// Returns the prompt directories in resolution order (project-local first, then global).
    public static var promptDirs: [String] {
        [localConfigDir + "/prompts", globalConfigDir + "/prompts"]
    }

    /// Parse CLI arguments for the skip-permissions flag.
    /// Returns true if `--dangerously-skip-permissions` or `--yolo` is present.
    public static func parseSkipPermissions(from args: [String]) -> Bool {
        args.contains { skipPermissionsOptions.contains($0) }
    }

    /// The command-line options that expose every tool regardless of the config.
    public static let skipPermissionsOptions: Set<String> = ["--dangerously-skip-permissions", "--yolo"]
}

private extension Dictionary where Key == String {
    /// Case-insensitive subscript lookup. Used so `perApp["Banking"]` matches
    /// `perApp["banking"]` in the JSON config.
    subscript(caseInsensitive key: String) -> Value? {
        let lower = key.lowercased()
        return first(where: { $0.key.lowercased() == lower })?.value
    }
}
