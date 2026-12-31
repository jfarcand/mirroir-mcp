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
// ABOUTME: Which iPhone apps any app may open: on, ask the owner first, or off, as the Permissions window sets them.
// ABOUTME: Kept in permissions.json as askApps and blockedApps; every other key of the owner's file stays.

import Foundation
import HelperLib

/// The iPhone apps with a rule of their own; every other one opens.
struct PhoneAppRules: Equatable, Sendable {

    enum Rule: Hashable, Sendable { case on, ask, off }

    struct Listed: Equatable, Sendable, Identifiable {
        let name: String
        let rule: Rule
        var id: String { AppNameKey.key(name) }
    }

    /// Sorted by name, each once.
    var apps: [Listed] = []
    /// Why the file cannot be read. It is not written then.
    var problem: String?

    static let askKey = "askApps"
    static let offKey = "blockedApps"

    /// What the file at `path` says. An app in both lists is off, as the server reads it.
    static func current(path: String = LocalAccess.livePath) -> PhoneAppRules {
        let reading = PermissionFile(paths: { [path] }).current()
        guard reading.problem == nil else { return PhoneAppRules(problem: reading.problem) }
        let off = (reading.config?.blockedApps ?? []).map { Listed(name: $0, rule: .off) }
        let ask = (reading.config?.askApps ?? []).map { Listed(name: $0, rule: .ask) }
        var seen: Set<String> = []
        let apps = (off + ask).filter { seen.insert($0.id).inserted }
        return PhoneAppRules(apps: apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
    }

    /// Give the app `name` this rule. Servers read it before their next action.
    ///
    /// - Throws: `PermissionFileEdit.Failure`, or the file's write error.
    static func set(_ name: String, to rule: Rule, path: String = LocalAccess.livePath) throws {
        try PermissionFileEdit.edit(path: path) { file in
            for (key, holds) in [(askKey, Rule.ask), (offKey, Rule.off)] {
                let listed = file[key] as? [String] ?? []
                let others = listed.filter { AppNameKey.key($0) != AppNameKey.key(name) } + (rule == holds ? [name] : [])
                // A key the owner left empty stays; one this leaves empty goes.
                if others != listed { file[key] = others.isEmpty ? nil : others }
            }
        }
    }
}

/// Changes some keys of `permissions.json` and keeps the others.
enum PermissionFileEdit {

    enum Failure: LocalizedError, Equatable {
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .unreadable(let problem): return "\(problem). It was left as it is: correct it, then try again."
            }
        }
    }

    private static let lock = NSLock()

    /// Apply `change` to the file at `path`, making it when there is none.
    ///
    /// - Throws: `Failure.unreadable` for a file mirroir cannot read, or the write error.
    static func edit(path: String, _ change: (inout [String: Any]) -> Void) throws {
        try lock.withLock {
            if let problem = PermissionFile(paths: { [path] }).current().problem { throw Failure.unreadable(problem) }
            // The file itself where `path` is a link to it: replacing the link would leave the file behind.
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            var file: [String: Any] = [:]
            if FileManager.default.fileExists(atPath: path) {
                file = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] ?? [:]
            }
            change(&file)
            let data = try JSONSerialization.data(withJSONObject: file,
                                                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Whole or not at all: a server may read it at any moment.
            try data.write(to: url, options: .atomic)
        }
    }
}
