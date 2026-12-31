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
// ABOUTME: The apps of this Mac that can use the iPhone through `mirroir connect`: which are here, connected or not.
// ABOUTME: Connects one by its own command line tool, or in Claude's settings file, kept as it was beside the changed one.

import Foundation

/// An app the menu bar app can connect by itself.
enum LocalApp: String, CaseIterable, Sendable {
    case claudeCode, claude, codex

    var name: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .claude: return "Claude Desktop"
        case .codex: return "Codex"
        }
    }
}

/// One app found on this Mac.
struct LocalAppStatus: Equatable, Sendable, Identifiable {
    enum State: Equatable, Sendable {
        case notConnected
        /// It runs `mirroir connect`.
        case connected
        /// It has an entry for mirroir that this app did not write or that is switched off. It stays as it is.
        case otherWay
        /// Its settings could not be read, so nothing is written there either.
        case unreadable
    }

    let app: LocalApp
    let state: State
    var id: String { app.rawValue }
}

/// One MCP server in an app's settings: a command, or an address.
struct LocalAppEntry: Equatable {
    let name: String
    var command: String?
    var arguments: [String] = []
    var url: String?
    /// Whether the app uses it: Codex keeps the ones its owner switched off.
    var isOn = true

    init(name: String, command: String? = nil, arguments: [String] = [], url: String? = nil) {
        self.name = name
        self.command = command
        self.arguments = arguments
        self.url = url
    }

    /// Reads an entry of an `mcpServers` object, or the `transport` of one Codex lists.
    init(name: String, fields: [String: Any]) {
        self.init(name: name, command: fields["command"] as? String, arguments: fields["args"] as? [String] ?? [],
                  url: fields["url"] as? String)
    }

    /// Whether it runs `connect` of a mirroir binary, wherever that binary is.
    var isConnect: Bool {
        guard isOn, let command, arguments == [ConnectCommand.commandName] else { return false }
        return LocalApps.binaryNames.contains((command as NSString).lastPathComponent)
    }

    /// Whether it leads to mirroir at all. Read from what it runs: the owner can give it any name.
    var reachesMirroir: Bool {
        let words = [name] + [command, url].compactMap { $0 } + arguments
        return words.contains { $0.lowercased().contains("mirroir") }
    }
}

/// Finds and connects the apps of this Mac.
struct LocalApps: Sendable {

    /// Why an app was not connected. Each description names the way on.
    enum Failure: LocalizedError, Equatable {
        case toolMissing(String)
        case toolFailed(String, String)
        case settings(String, String)

        var errorDescription: String? {
            switch self {
            case .toolMissing(let app): return "\(app) is no longer on this Mac."
            case .toolFailed(let app, let why): return "\(app) did not take the connection: \(why)"
            case .settings(let path, let why): return "\(path) was left as it is: \(why)"
            }
        }
    }

    /// The name of mirroir's entry in an app's settings.
    static let entryName = "mirroir"
    static let binaryNames: Set<String> = ["mirroir", "mirroir-mcp"]
    /// What the settings file is copied to before it changes.
    static let backupSuffix = ".before-mirroir"
    static let toolTimeoutSeconds = 30

    /// The binary the apps start: this app's own.
    let command: String
    let home: String
    /// Where command line tools are: an app that Finder opened inherits no PATH of the owner's.
    let toolDirectories: [String]
    let applications: String

    init(command: String, home: String = NSHomeDirectory(), toolDirectories: [String]? = nil,
         applications: String = "/Applications") {
        self.command = command
        self.home = home
        self.toolDirectories = toolDirectories
            ?? [home + "/.local/bin", home + "/.claude/local", "/opt/homebrew/bin", "/usr/local/bin"]
        self.applications = applications
    }

    private var claudeDirectory: String { home + "/Library/Application Support/Claude" }
    var claudeSettings: String { claudeDirectory + "/claude_desktop_config.json" }
    /// Claude's extensions, a directory each, and one settings file for each beside them.
    var claudeExtensions: String { claudeDirectory + "/Claude Extensions" }
    var claudeExtensionSettings: String { claudeDirectory + "/Claude Extensions Settings" }
    var claudeCodeSettings: String { home + "/.claude.json" }

    /// The settings an app this one does not know takes, as most MCP clients write them.
    var settingsToCopy: String {
        Self.text(of: ["mcpServers": [Self.entryName: entry]]) ?? ""
    }

    private var entry: [String: Any] { ["command": command, "args": [ConnectCommand.commandName]] }

    // MARK: - What is here

    /// The apps on this Mac. Slow: it asks Codex.
    func all() -> [LocalAppStatus] {
        LocalApp.allCases.compactMap { app in isHere(app) ? LocalAppStatus(app: app, state: state(of: app)) : nil }
    }

    private func isHere(_ app: LocalApp) -> Bool {
        switch app {
        case .claudeCode: return tool("claude") != nil
        case .codex: return tool("codex") != nil
        case .claude: return FileManager.default.fileExists(atPath: applications + "/Claude.app")
        }
    }

    private func state(of app: LocalApp) -> LocalAppStatus.State {
        guard let entries = try? entries(of: app) else { return .unreadable }
        // An entry whose binary is gone connects nothing: connecting again repairs it.
        let working = entries.filter { !$0.isConnect || isExecutable($0.command) }
        if working.contains(where: \.isConnect) { return .connected }
        return working.contains(where: \.reachesMirroir) ? .otherWay : .notConnected
    }

    private func isExecutable(_ path: String?) -> Bool {
        path.map { FileManager.default.isExecutableFile(atPath: $0) } ?? false
    }

    private func entries(of app: LocalApp) throws -> [LocalAppEntry] {
        switch app {
        case .claudeCode: return Self.entries(in: try settings(at: claudeCodeSettings))
        case .claude: return Self.entries(in: try settings(at: claudeSettings)) + activeClaudeExtensions()
        case .codex:
            let listed = try run("codex", ["mcp", "list", "--json"], for: app)
            guard let servers = try JSONSerialization.jsonObject(with: listed) as? [[String: Any]] else {
                throw Failure.toolFailed(app.name, "its list of servers could not be read")
            }
            return servers.compactMap { server in
                guard let name = server["name"] as? String else { return nil }
                var entry = LocalAppEntry(name: name, fields: server["transport"] as? [String: Any] ?? [:])
                entry.isOn = server["enabled"] as? Bool ?? true
                return entry
            }
        }
    }

    /// The extensions of Claude that are switched on: mirroir is one too. One switched off serves nothing, and
    /// shares nothing with an entry of the settings file, so it does not count.
    private func activeClaudeExtensions() -> [LocalAppEntry] {
        let directories = (try? FileManager.default.contentsOfDirectory(atPath: claudeExtensions)) ?? []
        return directories.compactMap { directory in
            guard let manifest = try? settings(at: "\(claudeExtensions)/\(directory)/manifest.json"),
                  let name = manifest["name"] as? String else { return nil }
            let own = try? settings(at: "\(claudeExtensionSettings)/\(directory).json")
            guard own?["isEnabled"] as? Bool ?? true else { return nil }
            let server = manifest["server"] as? [String: Any]
            return LocalAppEntry(name: name, fields: server?["mcp_config"] as? [String: Any] ?? [:])
        }
    }

    private static func entries(in settings: [String: Any]) -> [LocalAppEntry] {
        (settings["mcpServers"] as? [String: Any] ?? [:]).map {
            LocalAppEntry(name: $0.key, fields: $0.value as? [String: Any] ?? [:])
        }
    }

    // MARK: - Connecting

    /// Have `app` start `mirroir connect`. An app that is connected, by this or another way, stays as it is.
    ///
    /// - Throws: `Failure`; nothing was changed then.
    func connect(_ app: LocalApp) throws {
        guard isHere(app) else { throw Failure.toolMissing(app.name) }
        let entries = try entries(of: app)
        guard state(of: app) == .notConnected else { return }
        let leftover = entries.contains { $0.name == Self.entryName }
        switch app {
        case .claudeCode:
            if leftover { _ = try run("claude", ["mcp", "remove", "--scope", "user", Self.entryName], for: app) }
            _ = try run("claude", ["mcp", "add", "--scope", "user", Self.entryName, "--", command, ConnectCommand.commandName],
                        for: app)
        case .codex:
            if leftover { _ = try run("codex", ["mcp", "remove", Self.entryName], for: app) }
            _ = try run("codex", ["mcp", "add", Self.entryName, "--", command, ConnectCommand.commandName], for: app)
        case .claude:
            try connectClaude()
        }
    }

    /// Add mirroir to Claude's settings file, whose other settings stay. The file as it was is kept beside it.
    private func connectClaude() throws {
        let files = FileManager.default
        // A link to a file kept elsewhere stays a link.
        let path = URL(fileURLWithPath: claudeSettings).resolvingSymlinksInPath().path
        var settings = try settings(at: path)
        if let present = settings["mcpServers"], !(present is [String: Any]) {
            throw Failure.settings(path, "its mcpServers is not a list of servers")
        }
        var servers = settings["mcpServers"] as? [String: Any] ?? [:]
        servers[Self.entryName] = entry
        settings["mcpServers"] = servers
        guard let text = Self.text(of: settings) else { throw Failure.settings(path, "it could not be written as JSON") }
        do {
            try files.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
            if files.fileExists(atPath: path) {
                attributes[.posixPermissions] = try files.attributesOfItem(atPath: path)[.posixPermissions]
                let backup = path + Self.backupSuffix
                if files.fileExists(atPath: backup) { try files.removeItem(atPath: backup) }
                try files.copyItem(atPath: path, toPath: backup)
            }
            try Data(text.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
            try files.setAttributes(attributes, ofItemAtPath: path)
        } catch {
            throw Failure.settings(path, error.localizedDescription)
        }
    }

    /// The JSON object at `path`; empty when there is no file, or an empty one.
    private func settings(at path: String) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: path) else { return [:] }
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            guard !data.isEmpty else { return [:] }
            if let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] { return object }
        } catch {
            throw Failure.settings(path, "it could not be read (\(error.localizedDescription))")
        }
        throw Failure.settings(path, "it is not a JSON object")
    }

    private static func text(of object: [String: Any]) -> String? {
        (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self) }
    }

    // MARK: - The command line tools

    private func tool(_ name: String) -> String? {
        toolDirectories.map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// What `name` prints. Each change names the user's own settings, so where it runs decides nothing.
    private func run(_ name: String, _ arguments: [String], for app: LocalApp) throws -> Data {
        guard let path = tool(name) else { throw Failure.toolMissing(app.name) }
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home
        // A tool installed by npm is a script that looks for node.
        environment["PATH"] = (toolDirectories + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":")
        switch ChildProcess.run(executable: URL(fileURLWithPath: path), arguments: arguments, environment: environment,
                                timeoutSeconds: Self.toolTimeoutSeconds) {
        case .exited(0, let output, _):
            return output
        case .exited(let status, let output, let errors):
            let said = String(decoding: errors.isEmpty ? output : errors, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure.toolFailed(app.name, said.isEmpty ? "exit code \(status)" : said)
        case .timedOut:
            throw Failure.toolFailed(app.name, "no answer after \(Self.toolTimeoutSeconds) seconds")
        case .cannotStart(let why):
            throw Failure.toolFailed(app.name, why)
        }
    }
}
