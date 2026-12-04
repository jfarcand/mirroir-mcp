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
// ABOUTME: Interactive CLI command that configures iPhone keyboard layout.
// ABOUTME: Saves the choice to ~/.mirroir-mcp/settings.json so text is typed with that layout's keys.

import Foundation
import HelperLib

/// Interactive setup wizard for mirroir-mcp configuration.
///
/// Usage: `mirroir-mcp configure [--help]`
enum ConfigureCommand {

    /// Known keyboard layouts with display names.
    /// The value is the macOS TIS source ID suffix (e.g., "Canadian-CSA"
    /// resolves to "com.apple.keylayout.Canadian-CSA").
    static let layouts: [(name: String, description: String)] = [
        ("US", "US QWERTY (default)"),
        ("Canadian-CSA", "French (Canada)"),
        ("French-PC", "French (France)"),
        ("German", "German"),
        ("Spanish-ISO", "Spanish"),
        ("British", "British"),
        ("Italian", "Italian"),
        ("SwissFrench", "Swiss French"),
        ("SwissGerman", "Swiss German"),
        ("Portuguese", "Portuguese"),
    ]

    /// Refuse any argument: the command takes none, and it rewrites settings.
    ///
    /// - Throws: `CLIArgumentError` naming the argument.
    static func validate(_ arguments: [String]) throws {
        try CLIArguments.requireOnly([], in: arguments, command: "configure")
    }

    /// Ask for the iPhone keyboard layout and save it. Returns 0, 1 when
    /// nothing was chosen or saved, or 2 for refused arguments.
    static func run(arguments: [String]) -> Int32 {
        do {
            try validate(arguments)
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return CLIDispatch.usageExitCode
        }

        fputs("\niPhone Keyboard Layout\n", stderr)
        fputs("Select the keyboard layout used by your iPhone:\n\n", stderr)

        for (i, layout) in layouts.enumerated() {
            let marker = i == 0 ? " (default)" : ""
            fputs("  \(i + 1)) \(layout.description)\(marker)\n", stderr)
        }
        fputs("  \(layouts.count + 1)) Other (enter layout name)\n", stderr)
        fputs("\nEnter choice [1]: ", stderr)

        guard let line = readLine() else {
            fputs("\nNo answer (no terminal input); nothing was saved.\n", stderr)
            return 1
        }
        let input = line.trimmingCharacters(in: .whitespaces)

        let layoutName: String
        if input.isEmpty {
            layoutName = layouts[0].name
        } else if let choice = Int(input), choice >= 1, choice <= layouts.count {
            layoutName = layouts[choice - 1].name
        } else if let choice = Int(input), choice == layouts.count + 1 {
            fputs("Enter macOS keyboard layout name (e.g., 'Canadian-CSA'): ", stderr)
            guard let custom = readLine()?.trimmingCharacters(in: .whitespaces),
                  !custom.isEmpty else {
                fputs("No layout name entered.\n", stderr)
                return 1
            }
            layoutName = savedName(forCustomLayout: custom)
        } else {
            fputs("Invalid choice: '\(input)'\n", stderr)
            return 1
        }

        // Save to the global settings.json
        let saved = saveKeyboardLayout(layoutName)
        if saved {
            if layoutName == "US" {
                fputs("\nSaved: US QWERTY\n", stderr)
            } else {
                fputs("\nSaved: \(layoutName) → \(EnvConfig.globalSettingsPath)\n", stderr)
            }
            return 0
        } else {
            fputs("Failed to save settings.\n", stderr)
            return 1
        }
    }

    /// The name to save for a layout typed at the "Other" prompt: its
    /// source-ID suffix when this Mac has it under that name or display name
    /// ("Swiss German" saves "SwissGerman"), otherwise the name as typed,
    /// with a warning.
    static func savedName(forCustomLayout custom: String,
                          installed: [LayoutMapper.InstalledLayout] = LayoutMapper.installedLayouts()) -> String {
        let fullID = LayoutMapper.sourceID(forLayout: custom)
        if installed.contains(where: { $0.sourceID == fullID }) { return custom }
        if let match = LayoutMapper.installedSourceID(forLayout: custom, installed: installed) {
            return String(match.dropFirst("com.apple.keylayout.".count))
        }
        fputs("Warning: layout '\(fullID)' not found on this Mac.\n", stderr)
        fputs("Saving anyway — it may be available on other systems.\n", stderr)
        return custom
    }

    // MARK: - Settings File

    /// Save the keyboard layout to the global settings.json, keeping every
    /// other key. A file that exists but cannot be read or parsed is left as it
    /// is and the save fails: rewriting it would lose the settings it holds.
    static func saveKeyboardLayout(_ layout: String,
                                   settingsPath: String = EnvConfig.globalSettingsPath) -> Bool {
        let configDir = (settingsPath as NSString).deletingLastPathComponent

        // Ensure directory exists
        do {
            try FileManager.default.createDirectory(
                atPath: configDir, withIntermediateDirectories: true)
        } catch {
            fputs("Error creating config directory: \(error.localizedDescription)\n", stderr)
            return false
        }

        var settings: [String: Any]
        do {
            settings = try EnvConfig.loadSettingsFile(atPath: settingsPath)
        } catch {
            fputs("Error: \(settingsPath) cannot be read, so it was left unchanged: \(error)\n", stderr)
            fputs("Fix or remove it, then run configure again.\n", stderr)
            return false
        }

        // Update keyboard layout (empty string = US QWERTY, the default)
        settings["keyboardLayout"] = layout == "US" ? "" : layout

        // Write back, replacing the file in one step
        do {
            let data = try JSONSerialization.data(
                withJSONObject: settings,
                options: [.prettyPrinted, .sortedKeys])
            try data.write(to: URL(fileURLWithPath: settingsPath), options: .atomic)
            return true
        } catch {
            fputs("Error writing settings: \(error.localizedDescription)\n", stderr)
            return false
        }
    }

    /// The command's usage text.
    static var usage: String {
        """
        Usage: mirroir-mcp configure [options]

        Interactive setup for mirroir-mcp. Configures the iPhone keyboard
        layout for correct character input via iPhone Mirroring.

        The selected layout is saved to ~/.mirroir-mcp/settings.json.

        Options:
          --help, -h    Show this help

        Examples:
          mirroir-mcp configure
        """
    }
}
