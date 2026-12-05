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
// ABOUTME: Finds and reads the settings.json files EnvConfig takes its values from.
// ABOUTME: One environment variable names a single file to load instead, so a test run can leave the developer's settings out.

import Foundation

extension EnvConfig {

    /// Environment variable naming the only settings.json to load. When it is
    /// set and not empty, the project-local and global files are not read; a
    /// path where no file exists loads no settings at all.
    public static let settingsFileVariable = "MIRROIR_SETTINGS_FILE"

    /// The settings file name inside a config directory.
    static let settingsFileName = "settings.json"

    /// The settings this process runs with: the file `settingsFileVariable`
    /// names, or else the global file under the project-local one, key by key.
    static func loadSettings(
        environment: [String: String], localConfigDir: String, globalConfigDir: String
    ) -> [String: Any] {
        if let only = environment[settingsFileVariable], !only.isEmpty {
            return readSettingsFile(atPath: only)
        }
        return mergedSettings(
            localPath: (localConfigDir as NSString).appendingPathComponent(settingsFileName),
            globalPath: (globalConfigDir as NSString).appendingPathComponent(settingsFileName))
    }

    /// Merge the global file under the project-local file, key by key: a key
    /// in the project-local file overrides the same key in the global file,
    /// and every global key the project file does not set still applies.
    /// A missing file contributes nothing.
    static func mergedSettings(localPath: String, globalPath: String) -> [String: Any] {
        let global = readSettingsFile(atPath: globalPath)
        let local = readSettingsFile(atPath: localPath)
        return global.merging(local) { _, projectValue in projectValue }
    }

    /// Read one settings.json file; a missing or malformed file yields an
    /// empty dictionary (malformed files warn on stderr).
    static func readSettingsFile(atPath path: String) -> [String: Any] {
        do {
            return try loadSettingsFile(atPath: path)
        } catch {
            fputs("Warning: settings.json at \(path) cannot be used: \(error)\n", stderr)
            return [:]
        }
    }

    /// The global settings.json, the one `mirroir-mcp configure` writes.
    public static var globalSettingsPath: String {
        (PermissionPolicy.globalConfigDir as NSString).appendingPathComponent(settingsFileName)
    }

    /// Read one settings.json file: empty when it does not exist.
    ///
    /// - Throws: `SettingsFileError.notAnObject` when the file holds JSON that
    ///   is not an object, or the read or JSON error when it cannot be read or
    ///   parsed. A caller that rewrites the file must stop on these, or it
    ///   would replace every setting the file held.
    public static func loadSettingsFile(atPath path: String) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: path) else { return [:] }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SettingsFileError.notAnObject(path)
        }
        return json
    }
}

/// Why a settings.json file cannot be used.
public enum SettingsFileError: Error, Equatable, CustomStringConvertible {
    /// The file parses, but not as a JSON object.
    case notAnObject(String)

    public var description: String {
        switch self {
        case .notAnObject(let path): return "\(path) is not a JSON object"
        }
    }
}
