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
// ABOUTME: The owner's rules for each connected app, and the name the owner gave it, in access.json beside the grants.
// ABOUTME: Shared by the server, the menu bar app and `auth`; an app with no entry may only look.

import Foundation
import HelperLib

/// What the owner says of one grant.
struct AppAccess: Codable, Equatable, Sendable {
    /// The owner's own name for the app; nil keeps the one it gave itself.
    var name: String?
    var rules: CallerRules
}

/// Reads and writes `access.json`. All state is under `lock`; a change is lock, re-read, apply,
/// replace, as for the other OAuth state files. The rules live in a file of their own: a version of
/// mirroir that knows none rewrites `grants.json` without what it does not know.
///
/// The first authorization server that knows the rules leaves a mark beside the file. The grants that
/// exist then and have no entry were made before rules, with everything allowed, and keep it. From then
/// on a grant with no entry may only look, and so may every grant while the file is missing or cannot be
/// read. Until then a serve that knows no rules may be running: the menu bar app and `auth` say that
/// every grant has everything, whatever they stored for later.
final class AppAccessStore: @unchecked Sendable {
    // @unchecked Sendable: `apps`, `stamp` and `lastLook` are guarded by `lock`.

    static let fileName = "access.json"
    /// Written once, by the first server that applies the rules; never read for its content.
    static let markName = "access-started.json"

    /// The rules cannot be read. Unlike the other state files, moving this one aside leaves the apps
    /// approved so far looking only.
    struct Damaged: LocalizedError {
        let path: String
        var errorDescription: String? {
            "\(path) cannot be read, so what each app may do is not known. Move it aside: every app may then "
                + "only look, until you change it in mirroir's menu or with `mirroir-mcp auth access`."
        }
    }

    private struct AccessFile: Codable {
        var apps: [String: AppAccess]
    }

    private struct Mark: Codable {
        let version: String
    }

    /// Whether a server that applies the rules has run on this Mac.
    let isStarted: Bool

    private let directory: String
    private let path: String
    private let reloadInterval: TimeInterval
    private let uptime: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private var apps: [String: AppAccess] = [:]
    private var stamp: OAuthStateFile.Stamp?
    private var lastLook = -TimeInterval.infinity

    /// - Parameter starts: Whether this is the authorization server, which applies the rules from now on.
    /// - Throws: a state-file error for a file that cannot be trusted or read.
    init(directory: String, starts: Bool = false, reloadInterval: TimeInterval = TimeInterval(TimingConstants.oauthStateReloadIntervalSeconds),
         uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) throws {
        self.directory = directory
        self.path = directory + "/" + Self.fileName
        self.reloadInterval = reloadInterval
        self.uptime = uptime
        let mark = directory + "/" + Self.markName
        if starts, OAuthStateFile.stamp(of: mark) == nil {
            let file = path
            try OAuthStateFile.withExclusiveLock(in: directory) {
                let stored = try Self.stored(at: file)
                try OAuthStateFile.write(AccessFile(apps: try Self.earlierApps(in: directory).merging(stored) { $1 }), to: file)
                try OAuthStateFile.write(Mark(version: MirroirVersion.current), to: mark)
            }
        }
        isStarted = OAuthStateFile.stamp(of: mark) != nil
        try lock.withLock { try read() }
    }

    private static func stored(at path: String) throws -> [String: AppAccess] {
        do {
            return try OAuthStateFile.read(AccessFile.self, from: path)?.apps ?? [:]
        } catch OAuthStateFile.StateError.malformed {
            throw Damaged(path: path)
        }
    }

    /// The grants made before rules, each with everything.
    private static func earlierApps(in directory: String) throws -> [String: AppAccess] {
        Dictionary(uniqueKeysWithValues: try OAuthGrantStore.storedGrantIDs(in: directory)
            .map { ($0, AppAccess(rules: .everything)) })
    }

    /// What the app of `grantID` may do now. A machine client is made by the owner on the command
    /// line for its own scripts, and may do everything.
    func rules(for grantID: String) -> CallerRules {
        if grantID.hasPrefix(OAuthGrantStore.clientGrantPrefix) { return .everything }
        return access(of: grantID)?.rules ?? .lookOnly
    }

    /// The owner's entry for `grantID`, if there is one.
    func access(of grantID: String) -> AppAccess? {
        lock.withLock {
            reloadIfChanged()
            return apps[grantID]
        }
    }

    /// Store `access` for `grantID`.
    ///
    /// - Throws: a state-file error; nothing changes then.
    func set(_ access: AppAccess, for grantID: String) throws {
        try change { $0[grantID] = access }
    }

    /// Forget the grants `grantIDs`.
    func remove(_ grantIDs: [String]) throws {
        try change { apps in grantIDs.forEach { apps[$0] = nil } }
    }

    private func change(_ body: (inout [String: AppAccess]) -> Void) throws {
        try lock.withLock {
            try OAuthStateFile.withExclusiveLock(in: directory) {
                try read()
                var changed = apps
                body(&changed)
                guard changed != apps else { return }
                try OAuthStateFile.write(AccessFile(apps: changed), to: path)
                apps = changed
                stamp = OAuthStateFile.stamp(of: path)
            }
        }
    }

    // MARK: - Under the lock

    private func read() throws {
        let current = OAuthStateFile.stamp(of: path)
        apps = try Self.stored(at: path)
        if !isStarted { apps = try Self.earlierApps(in: directory).merging(apps) { $1 } }
        stamp = current
    }

    private func reloadIfChanged() {
        let current = uptime()
        guard current - lastLook >= reloadInterval else { return }
        lastLook = current
        guard OAuthStateFile.stamp(of: path) != stamp else { return }
        do {
            try read()
        } catch {
            apps = [:]
            stamp = nil
            DebugLog.persist("oauth", "access.json cannot be read, so every app may only look: \(error)")
        }
    }
}
