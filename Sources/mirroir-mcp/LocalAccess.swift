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
// ABOUTME: What the apps of this Mac may do with the iPhone, as the menu bar app asks it: look, or use it.
// ABOUTME: Writes permissions.json only where there is none, or over a choice it wrote; the owner's own rules stay as they are.

import Foundation
import HelperLib

/// The owner's answer for every app of this Mac, read from and written to `permissions.json`.
enum LocalAccess: Equatable, Sendable {
    /// The file says nothing about it, or there is none, so the apps may look only.
    case undecided
    case lookOnly
    case everything
    /// The file says something this choice cannot, so the owner wrote it.
    case custom

    /// Why the choice was not written.
    enum Failure: LocalizedError, Equatable {
        case ownFile(String)

        var errorDescription: String? {
            switch self {
            case .ownFile(let path): return "\(path) holds rules of your own, so it was left as it is. Change it there."
            }
        }
    }

    static var livePath: String { PermissionPolicy.globalConfigDir + "/permissions.json" }
    private static let allowKey = "allow"
    private static let everyTool = "*"

    /// The tools the file allows beyond looking; nil for an answer that is not a choice.
    private var allowed: [String]? {
        switch self {
        case .lookOnly: return []
        case .everything: return [Self.everyTool]
        case .undecided, .custom: return nil
        }
    }

    /// What the file at `path` says.
    static func current(path: String = livePath) -> LocalAccess {
        guard FileManager.default.fileExists(atPath: path) else { return .undecided }
        guard PermissionFile(paths: { [path] }).current().problem == nil,
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              var file = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .custom }
        // The Permissions window writes these, and they do not change what this choice says.
        for key in [PhoneAppRules.askKey, PhoneAppRules.offKey] { file[key] = nil }
        if file.isEmpty { return .undecided }
        guard file.count == 1, let allowed = file[allowKey] as? [String] else { return .custom }
        return [.lookOnly, .everything].first { $0.allowed == allowed } ?? .custom
    }

    /// Write this choice to `path`, next to the rules of the iPhone's apps. The agent reads it when it starts.
    ///
    /// - Throws: `Failure.ownFile`, or the file's write error.
    func save(path: String = LocalAccess.livePath) throws {
        guard let allowed, Self.current(path: path) != .custom else { throw Failure.ownFile(path) }
        try PermissionFileEdit.edit(path: path) { $0[Self.allowKey] = allowed }
    }
}
