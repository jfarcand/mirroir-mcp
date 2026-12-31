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
// ABOUTME: What the phone's owner lets one connected app do: everything, look only, or a choice of actions and iPhone apps.
// ABOUTME: Rules only narrow what permissions.json allows; CallerScope carries them to every check of the running call.

import Foundation

/// The owner's rules for one connected app.
public struct CallerRules: Codable, Equatable, Sendable {

    /// The three choices the owner makes first.
    public enum Level: String, Codable, Sendable, CaseIterable {
        /// Whatever this Mac allows.
        case everything
        /// Read the screen, and nothing else.
        case lookOnly
        /// What the fields below say.
        case chosen
        /// Nothing: its access was withdrawn while a call of its own still runs.
        case removed
    }

    /// One iPhone app the owner listed, and whether it may open.
    public struct ListedApp: Codable, Equatable, Sendable {
        /// Its name, as the owner picked or typed it.
        public let name: String
        public var opens: Bool
        /// Its names in other languages: iOS opens an app under each. Written only when there are some.
        public let otherNames: [String]

        /// - Parameter otherNames: `name` and repeats of it are left out.
        public init(_ name: String, opens: Bool, otherNames: [String] = []) {
            self.name = name
            self.opens = opens
            self.otherNames = otherNames.filter { AppNameKey.key($0) != AppNameKey.key(name) }
        }

        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            self.init(try values.decode(String.self, forKey: .name), opens: try values.decode(Bool.self, forKey: .opens),
                      otherNames: try values.decodeIfPresent([String].self, forKey: .otherNames) ?? [])
        }

        public func encode(to encoder: any Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(name, forKey: .name)
            try values.encode(opens, forKey: .opens)
            if !otherNames.isEmpty { try values.encode(otherNames, forKey: .otherNames) }
        }

        private enum CodingKeys: String, CodingKey { case name, opens, otherNames }

        /// Whether this is the app that goes by `appName`.
        public func isNamed(_ appName: String) -> Bool { AppNameKey.contains([name] + otherNames, appName) }
    }

    public var level: Level
    public var tapAndType: Bool
    /// Whether the App Store may open.
    public var installApps: Bool
    public var readCopiedText: Bool
    public var readNotifications: Bool
    /// Whether the network may change and the Settings app may open.
    public var changeSettings: Bool
    /// Whether an app that `apps` does not list may open.
    public var otherApps: Bool
    public var apps: [ListedApp]

    public init(level: Level, tapAndType: Bool = true, installApps: Bool = false, readCopiedText: Bool = false,
                readNotifications: Bool = false, changeSettings: Bool = false, otherApps: Bool = true,
                apps: [ListedApp] = []) {
        self.level = level
        self.tapAndType = tapAndType
        self.installApps = installApps
        self.readCopiedText = readCopiedText
        self.readNotifications = readNotifications
        self.changeSettings = changeSettings
        self.otherApps = otherApps
        self.apps = apps
    }

    public static let everything = CallerRules(level: .everything)
    /// What an app has until its owner says otherwise.
    public static let lookOnly = CallerRules(level: .lookOnly)
    /// What is left of an app whose access was withdrawn.
    public static let removed = CallerRules(level: .removed)
    /// What choosing starts from: input, and none of the rest.
    public static let chosen = CallerRules(level: .chosen)

    /// Whether these rules let a tool that needs `need` run.
    public func allows(_ need: CallerNeed) -> Bool {
        switch level {
        case .everything: return true
        case .lookOnly: return need == .look
        case .removed: return false
        case .chosen:
            switch need {
            case .look: return true
            case .tapAndType: return tapAndType
            case .readCopiedText: return readCopiedText
            case .readNotifications: return readNotifications
            case .openNotification: return readNotifications && tapAndType
            case .changeSettings: return changeSettings
            case .everything: return false
            }
        }
    }

    /// Whether some iPhone app is kept closed: what is on screen then decides what a tap may do.
    public var limitsApps: Bool {
        level == .chosen && (!installApps || !changeSettings || !otherApps || apps.contains { !$0.opens })
    }

    /// Whether the list lets `appName` open; nil when it is not listed.
    func listed(_ appName: String) -> Bool? {
        let found = apps.filter { $0.isNamed(appName) }
        return found.isEmpty ? nil : found.allSatisfy(\.opens)
    }
}

/// What a tool needs from the caller's rules.
public enum CallerNeed: Sendable, Equatable, CaseIterable {
    case look
    case tapAndType
    case readCopiedText
    case readNotifications
    /// A press on a banner: it reads one and opens its app.
    case openNotification
    case changeSettings
    /// Reaches past the iPhone's screen: this Mac's files, notes the owner's own agents read back,
    /// sound, or another window.
    case everything

    /// What each tool needs. A tool missing here needs everything.
    static let byTool: [String: CallerNeed] = [
        "screenshot": .look, "describe_screen": .look, "classify_screen": .look, "get_orientation": .look,
        "status": .look, "check_health": .look, "list_targets": .look, "list_skills": .look, "get_skill": .look,
        "tap": .tapAndType, "swipe": .tapAndType, "drag": .tapAndType, "type_text": .tapAndType,
        "press_key": .tapAndType, "long_press": .tapAndType, "double_tap": .tapAndType, "touch": .tapAndType,
        "pinch": .tapAndType, "rotate": .tapAndType, "hold_keys": .tapAndType, "shake": .tapAndType,
        "launch_app": .tapAndType, "open_url": .tapAndType, "press_home": .tapAndType,
        "press_app_switcher": .tapAndType, "press_back": .tapAndType, "spotlight": .tapAndType,
        "scroll_to": .tapAndType, "scroll_to_top": .tapAndType, "reset_app": .tapAndType,
        "restart_mirroring": .tapAndType, "measure": .tapAndType, "run_steps": .tapAndType,
        "read_clipboard": .readCopiedText, "notifications": .readNotifications,
        "open_notification": .openNotification, "set_network": .changeSettings,
        "listen": .everything, "start_recording": .everything, "stop_recording": .everything,
        "calibrate_component": .everything, "switch_target": .everything, "record_step": .everything,
        "save_compiled": .everything, "generate_skill": .everything, "save_note": .everything, "get_notes": .everything,
    ]

    /// What `tool` needs.
    public static func of(_ tool: String) -> CallerNeed { byTool[tool.lowercased()] ?? .everything }
}

/// The rules of the caller whose tool call runs on this thread. Nil for the owner: stdio, the static
/// serve token, a command on this Mac. Read at each check, so a change applies to the next action.
public enum CallerScope {
    /// The rules in a type of their own. A function type as the task-local value crashes every tool
    /// call in a release build by the macOS 26 toolchain: it names the type in a form the Swift
    /// runtime cannot read.
    private struct Source: Sendable {
        let read: @Sendable () -> CallerRules
    }

    @TaskLocal private static var source: Source?

    public static var rules: (@Sendable () -> CallerRules)? { source?.read }

    /// Run `operation` with `rules` as the caller's.
    public static func withRules<Result>(_ rules: (@Sendable () -> CallerRules)?,
                                         operation: () throws -> Result) rethrows -> Result {
        try $source.withValue(rules.map { Source(read: $0) }, operation: operation)
    }
}
