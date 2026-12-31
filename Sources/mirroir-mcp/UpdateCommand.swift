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
// ABOUTME: CLI command that upgrades mirroir-mcp the way it was installed: Homebrew, a source checkout, npx or an MCP bundle.
// ABOUTME: The channel is read from where the running binary lives; --dry-run prints the upgrade without running it.

import Foundation
import HelperLib

/// How this copy of mirroir-mcp was installed, read from its executable path.
enum InstallChannel: Equatable {
    case homebrew
    /// A git checkout built with `mirroir.sh` or the curl installer; the path is its root.
    case source(root: String)
    case npx
    case mcpBundle
    /// The menu bar app, which updates itself.
    case app
    case unknown

    /// The channel of the binary at `executable` (symlinks already resolved).
    /// `isGitCheckout` says whether a directory holds a `.git`.
    static func of(executable: String, isGitCheckout: (String) -> Bool) -> InstallChannel {
        if executable.contains("/Cellar/mirroir-mcp/") { return .homebrew }
        if executable.contains("/_npx/") || executable.contains("/node_modules/mirroir-mcp/") { return .npx }
        if executable.contains("/Claude Extensions/") { return .mcpBundle }
        if executable.contains("/\(AppUpdate.appName)/Contents/MacOS/") { return .app }
        if let range = executable.range(of: "/.build/") {
            let root = String(executable[..<range.lowerBound])
            if isGitCheckout(root) { return .source(root: root) }
        }
        return .unknown
    }

    /// The shell command that upgrades this channel, or nil when the upgrade
    /// is a manual step.
    var command: String? {
        switch self {
        case .homebrew: return "brew upgrade mirroir-mcp"
        case .source(let root):
            let quoted = Self.shellQuoted(root)
            return "git -C \(quoted) pull --ff-only && cd \(quoted) && ./mirroir.sh"
        case .npx, .mcpBundle, .app, .unknown: return nil
        }
    }

    /// `text` as one single-quoted shell word: a quote inside it closes the
    /// quoting, is escaped, and reopens it, so no character of a path runs.
    static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// What to do for this channel, in one or two sentences.
    var advice: String {
        switch self {
        case .homebrew:
            return "Installed with Homebrew."
        case .source(let root):
            return "Installed from the source checkout at \(root)."
        case .npx:
            return "Run through npx, which keeps using the copy it cached. Point your MCP config at "
                + "`npx -y mirroir-mcp@latest` so each start fetches the newest release."
        case .mcpBundle:
            return "Installed as an MCP bundle. Download the newest mirroir-mcp.mcpb from "
                + "https://github.com/jfarcand/mirroir-mcp/releases/latest and open it."
        case .app:
            return "Installed as the mirroir app. Its menu offers the update when there is one."
        case .unknown:
            return "The install channel could not be told from this binary's path. Reinstall with "
                + "the method you used first (see https://github.com/jfarcand/mirroir-mcp#install)."
        }
    }
}

/// Upgrades this install.
///
/// Usage: `mirroir-mcp update [--dry-run] [--help]`
enum UpdateCommand {

    /// The option that prints the upgrade command without running it.
    static let dryRunOption = "--dry-run"

    /// Refuse anything but `--dry-run`: a mistyped option must never start an upgrade.
    ///
    /// - Throws: `CLIArgumentError` naming the argument this command does not take.
    static func validate(_ arguments: [String]) throws {
        try CLIArguments.requireOnly([dryRunOption], in: arguments, command: "update")
    }

    /// Upgrade this install. Returns the upgrade command's exit code, or 2 for
    /// refused arguments.
    static func run(arguments: [String]) -> Int32 {
        do {
            try validate(arguments)
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return CLIDispatch.usageExitCode
        }
        let path = ExecutablePathIsolation.startedFrom() ?? Bundle.main.executablePath ?? CommandLine.arguments[0]
        let executable = URL(fileURLWithPath: path)
            .resolvingSymlinksInPath().path
        let channel = InstallChannel.of(executable: executable) { root in
            FileManager.default.fileExists(atPath: (root as NSString).appendingPathComponent(".git"))
        }
        fputs("mirroir-mcp \(MirroirVersion.current). \(channel.advice)\n", stderr)
        guard let command = channel.command else { return 0 }
        if arguments.contains(dryRunOption) {
            fputs("Would run: \(command)\n", stderr)
            return 0
        }
        fputs("Running: \(command)\n", stderr)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", command]
        do {
            try process.run()
        } catch {
            fputs("Could not run the upgrade: \(error.localizedDescription)\n", stderr)
            return 1
        }
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// The command's usage text.
    static var usage: String {
        """
            Usage: mirroir-mcp update [--dry-run]

            Upgrades mirroir-mcp the way it was installed: `brew upgrade` for Homebrew,
            `git pull` and `mirroir.sh` for a source checkout. For npx and MCP bundles
            it says what to change instead.

            --dry-run   Print the upgrade command without running it
            """
    }
}
