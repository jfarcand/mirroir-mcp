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
// ABOUTME: The browsers signed in as the owner on the sharing page, in browsers.json: what each says it is, and when it was used.
// ABOUTME: Only the hash of a browser's cookie is kept. A sign-in lapses by itself, and one ended here never comes back.

import Foundation
import HelperLib

/// A browser signed in as the owner.
struct OwnerBrowser: Codable, Equatable, Sendable {
    let id: UUID
    let cookieHash: String
    /// What it says it is.
    let label: String
    let signedInAt: Date
    var lastUsedAt: Date

    private var unusedUntil: Date { lastUsedAt + TimeInterval(TimingConstants.sharingSignInUnusedSeconds) }
    private var signedInUntil: Date { signedInAt + TimeInterval(TimingConstants.sharingSignInMaxSeconds) }

    /// When it lapses if it is not used again.
    var lapsesAt: Date { min(unusedUntil, signedInUntil) }
    /// Whether another use would put that off.
    var lapsesByUse: Bool { unusedUntil < signedInUntil }
}

/// Session accumulator over `browsers.json`. Another process can change the
/// file, so a change reads it again under the directory's lock. `fileLock` is
/// taken before `lock`, which guards memory and is never held over a file.
final class OwnerBrowserStore: @unchecked Sendable {
    // @unchecked Sendable: every mutable property is guarded by `lock`.

    private struct BrowsersFile: Codable {
        static let currentVersion = 1
        var version = BrowsersFile.currentVersion
        var browsers: [OwnerBrowser] = []
    }

    private let directory: String
    private let path: String
    private let now: @Sendable () -> Date

    private let fileLock = NSLock()
    private let lock = NSLock()
    private var browsers: [UUID: OwnerBrowser] = [:]
    /// When each was last used, as far as the file says.
    private var savedUse: [UUID: Date] = [:]
    /// Signed out here. Whatever a file says, they stay so.
    private var signedOut: Set<UUID> = []
    private var stamp: OAuthStateFile.Stamp?

    /// Load the browsers in `directory`. With a file that cannot be read nobody
    /// is signed in, and the next sign-in starts it again.
    init(directory: String = SharingStateFile.defaultDirectory, now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        path = directory + "/" + SharingStateFile.browsersFileName
        self.now = now
        noticeExternalChanges()
    }

    // MARK: - Checks

    /// The browser that presents the cookie value `cookie`, now used once more.
    func browser(presenting cookie: String) -> OwnerBrowser? {
        let hash = OAuthSecret.hash(cookie)
        let current = now()
        let (known, isStale) = lock.withLock { () -> (OwnerBrowser?, Bool) in
            guard var browser = browsers.values.first(where: { $0.cookieHash == hash }),
                  browser.lapsesAt > current else { return (nil, false) }
            let isStale = current.timeIntervalSince(savedUse[browser.id] ?? .distantPast)
                >= TimeInterval(TimingConstants.sharingSignInUseSavedSeconds)
            browser.lastUsedAt = max(browser.lastUsedAt, current)
            browsers[browser.id] = browser
            return (browser, isStale)
        }
        // A use that is not saved only makes the sign-in lapse sooner.
        if isStale { try? change { _ in } }
        return known
    }

    /// Whether a browser is signed in with the cookie value `cookie`, without counting a use.
    func knows(_ cookie: String) -> Bool {
        let (hash, current) = (OAuthSecret.hash(cookie), now())
        return lock.withLock { browsers.values.contains { $0.cookieHash == hash && $0.lapsesAt > current } }
    }

    /// Whoever is signed in, the last used first.
    func all() -> [OwnerBrowser] {
        let current = now()
        return lock.withLock { browsers.values.filter { $0.lapsesAt > current } }
            .sorted { ($1.lastUsedAt, $0.id.uuidString) < ($0.lastUsedAt, $1.id.uuidString) }
    }

    // MARK: - Changes

    /// Sign a browser in. Returns the value of its cookie, which is not kept.
    ///
    /// - Throws: a state-file error; the browser is not signed in then.
    func signIn(label: String) throws -> String {
        let cookie = OAuthSecret.base64URL(OAuthSecret.randomBytes(TimingConstants.oauthApprovalBrowserBytes))
        let current = now()
        let browser = OwnerBrowser(
            id: UUID(), cookieHash: OAuthSecret.hash(cookie),
            label: TerminalText.clean(label, max: TimingConstants.sharingMaxNameCharacters),
            signedInAt: current, lastUsedAt: current)
        try change { browsers in
            browsers[browser.id] = browser
            let kept = browsers.values.sorted { $0.lastUsedAt > $1.lastUsedAt }
                .prefix(TimingConstants.sharingMaxSignedInBrowsers)
            browsers = Dictionary(uniqueKeysWithValues: kept.map { ($0.id, $0) })
        }
        return cookie
    }

    /// Sign the browser `id` out, in memory first. When that cannot be saved
    /// the file is removed, which signs everyone out.
    ///
    /// - Throws: when the file can be neither written nor removed: the browser
    ///   is refused until serve stops, and could be signed in again after.
    func signOut(_ id: UUID) throws {
        try signOut { $0 == id }
    }

    func signOutAll() throws {
        try signOut { _ in true }
    }

    private func signOut(where matches: (UUID) -> Bool) throws {
        lock.withLock {
            let out = browsers.keys.filter(matches)
            signedOut.formUnion(out)
            out.forEach { browsers[$0] = nil }
        }
        do {
            try change { browsers in browsers = browsers.filter { !matches($0.key) } }
        } catch {
            DebugLog.persist("sharing", "a sign-out could not be saved, so every browser is signed out: \(error)")
            try fileLock.withLock {
                try PrivateFile.remove(path: path)
                lock.withLock {
                    browsers = [:]
                    stamp = nil
                }
            }
        }
    }

    /// Read the file again if another process changed it.
    func noticeExternalChanges() {
        fileLock.withLock {
            let found = OAuthStateFile.stamp(of: path)
            guard found != lock.withLock({ stamp }) else { return }
            let read = readFile()
            lock.withLock { take(read, stamp: found) }
        }
    }

    // MARK: - The file

    private func change(_ body: (inout [UUID: OwnerBrowser]) -> Void) throws {
        try fileLock.withLock {
            try OAuthStateFile.withExclusiveLock(in: directory) {
                let current = now()
                let read = readFile()
                var next = lock.withLock { () -> [UUID: OwnerBrowser] in
                    Dictionary(read.filter { !signedOut.contains($0.id) }.map { browser in
                        var merged = browser
                        merged.lastUsedAt = max(browser.lastUsedAt, browsers[browser.id]?.lastUsedAt ?? .distantPast)
                        return (browser.id, merged)
                    }, uniquingKeysWith: { _, last in last })
                }
                body(&next)
                let kept = next.values.filter { $0.lapsesAt > current }.sorted { $0.id.uuidString < $1.id.uuidString }
                try OAuthStateFile.write(BrowsersFile(browsers: kept), to: path)
                let found = OAuthStateFile.stamp(of: path)
                lock.withLock { take(kept, stamp: found) }
            }
        }
    }

    /// Under `lock`.
    private func take(_ read: [OwnerBrowser], stamp found: OAuthStateFile.Stamp?) {
        let used = browsers.mapValues(\.lastUsedAt)
        let kept = Dictionary(read.filter { !signedOut.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        savedUse = kept.mapValues(\.lastUsedAt)
        browsers = kept.mapValues { browser in
            var merged = browser
            merged.lastUsedAt = max(browser.lastUsedAt, used[browser.id] ?? .distantPast)
            return merged
        }
        stamp = found
    }

    private func readFile() -> [OwnerBrowser] {
        do {
            guard let file = try OAuthStateFile.read(BrowsersFile.self, from: path) else { return [] }
            guard file.version == BrowsersFile.currentVersion else { throw OAuthStateFile.StateError.malformed(path) }
            return file.browsers
        } catch {
            DebugLog.persist("sharing", "browsers.json could not be read; every browser is signed out: \(error)")
            return []
        }
    }
}
