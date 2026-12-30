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
// ABOUTME: Reads permissions.json as it is now, so an owner's edit applies to the next call without a restart.
// ABOUTME: A file that cannot be read keeps the last lists that could, and says so; it never reads as "no rules".

import Foundation

/// What `permissions.json` says at one moment.
public struct PermissionReading: Sendable {
    /// The rules in force: the file's, or the last ones read while the file cannot be.
    public let config: PermissionConfig?
    /// Why the file cannot be read, naming it. Nil when it reads, or there is none.
    public let problem: String?

    public init(config: PermissionConfig?, problem: String? = nil) {
        self.config = config
        self.problem = problem
    }

    /// A file is there and no version of it was ever read: its lists are unknown, not empty.
    public var rulesUnknown: Bool { problem != nil && config == nil }
}

/// `permissions.json`, read again on every `current()`: the project's own when
/// there is one, the global one otherwise.
public final class PermissionFile: @unchecked Sendable {
    // @unchecked Sendable: `lastRead` is under `lock`.

    private let paths: @Sendable () -> [String]
    private let lock = NSLock()
    private var lastRead: PermissionConfig?

    /// - Parameter paths: Where the file may be, first match wins.
    public init(paths: @escaping @Sendable () -> [String] = { PermissionFile.defaultPaths }) {
        self.paths = paths
    }

    /// The project-local file, then the global one.
    public static var defaultPaths: [String] {
        [PermissionPolicy.localConfigDir, PermissionPolicy.globalConfigDir].map { $0 + "/permissions.json" }
    }

    /// The first of `paths` that exists.
    private static func existing(_ paths: [String]) -> String? {
        paths.first { FileManager.default.fileExists(atPath: $0) }
    }

    /// The file whose rules apply, as an owner would write it: the global one
    /// when none exists, since that is the one to create.
    public static func pathInForce(_ paths: [String] = defaultPaths) -> String {
        ((existing(paths) ?? paths.last ?? "") as NSString).abbreviatingWithTildeInPath
    }

    /// The rules in force now. A file the owner removed leaves no rules; one
    /// that is there and does not read leaves the last that did.
    public func current() -> PermissionReading {
        lock.withLock {
            guard let path = Self.existing(paths()) else {
                lastRead = nil
                return PermissionReading(config: nil)
            }
            do {
                let config = try JSONDecoder().decode(
                    PermissionConfig.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
                lastRead = config
                return PermissionReading(config: config)
            } catch {
                return PermissionReading(config: lastRead, problem: "\(path) cannot be read: \(Self.cause(error))")
            }
        }
    }

    /// What is wrong with the file, in words that lead to the place in it.
    private static func cause(_ error: Error) -> String {
        switch error {
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context),
             DecodingError.keyNotFound(_, let context):
            let place = context.codingPath.map(\.stringValue).joined(separator: ".")
            return place.isEmpty ? context.debugDescription : "\(place): \(context.debugDescription)"
        case DecodingError.dataCorrupted(let context):
            let detail = (context.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String
            return "it is not valid JSON" + (detail.map { " (\($0))" } ?? "")
        default:
            return error.localizedDescription
        }
    }
}
