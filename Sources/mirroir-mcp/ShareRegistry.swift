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
// ABOUTME: The live shares: made, given links, a browser let in, given more time, and ended. Kept in shares.json.
// ABOUTME: Checks read memory only; an end counts at once in memory, before and even without a save.

import Foundation
import HelperLib

/// Session accumulator for the live shares, and the last word on whether a
/// guest may watch.
///
/// Two locks, always taken in this order:
/// - `fileLock` is held for a whole change: read the file, apply, write.
/// - `lock` guards memory. Nothing is read, written or called while it is
///   held, so a check never waits for a disk.
///
/// An ended share is remembered in `ended` for as long as the process runs, and
/// left out of every file read: no failed save, re-read or other process brings
/// it back. Ids are never reused, so this stops no later share.
final class ShareRegistry: @unchecked Sendable {
    // @unchecked Sendable: every mutable property is guarded by `lock`; `fileLock` orders the writers.

    /// What became of an end once `saveEnds` tried to write it.
    enum SaveOutcome: Equatable, Sendable {
        case saved
        /// The ends could not be written, so the file was removed: these other shares ended too.
        case everyoneEnded([Share])
        /// They are not on disk. The ends hold until serve stops.
        case notSaved
    }

    private let directory: String
    private let path: String
    private let now: @Sendable () -> Date
    private let uptime: @Sendable () -> TimeInterval
    private let reloadInterval: TimeInterval

    private let fileLock = NSLock()
    private let lock = NSLock()
    private var shares: [ShareID: Share] = [:]
    /// Every share ended here, with when.
    private var ended: [ShareID: Date] = [:]
    /// Those of `ended` that the file on disk may still hold.
    private var unsaved: Set<ShareID> = []
    /// How often every share was ended, and how many of those times are on
    /// disk. In between, whatever a file holds is ended too, seen before or not.
    private var stopsAsked = 0
    private var stopsWritten = 0
    private var stoppingAll: Bool { stopsAsked > stopsWritten }
    /// Shares gone that nobody was told about yet, found while changing the file.
    private var vanished: [Share] = []
    private var stamp: OAuthStateFile.Stamp?
    private var lastLook = -TimeInterval.infinity
    private var unreadable = false

    /// Load the shares in `directory`. With a file that cannot be read nobody
    /// may watch, and ending every share removes it: serve and the apps that
    /// use it go on.
    init(directory: String = SharingStateFile.defaultDirectory,
         reloadInterval: TimeInterval = TimeInterval(TimingConstants.oauthStateReloadIntervalSeconds),
         now: @escaping @Sendable () -> Date = { Date() },
         uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.directory = directory
        path = directory + "/" + SharingStateFile.sharesFileName
        self.reloadInterval = reloadInterval
        self.now = now
        self.uptime = uptime
        stamp = OAuthStateFile.stamp(of: path)
        do {
            shares = Self.byID(try SharingStateFile.readShares(from: path).shares)
        } catch {
            unreadable = true
            // No stamp, so the file is read again as soon as it can be.
            stamp = nil
        }
    }

    // MARK: - Checks

    /// When `guest` must stop watching, or nil when they may not watch now.
    func end(for guest: GuestIdentity) -> Date? {
        let current = now()
        return lock.withLock {
            guard let share = live(guest.share, at: current),
                  ShareRules.mayWatch(share, admission: guest.admission, at: current) else { return nil }
            return share.endsAt
        }
    }

    /// The live share `id`.
    func share(_ id: ShareID) -> Share? {
        let current = now()
        return lock.withLock { live(id, at: current) }
    }

    /// The live share a link belongs to, whether or not the link can still be used.
    func share(forLink hash: String) -> Share? {
        first { $0.links.contains { $0.hash == hash } }
    }

    /// The live share the browser with this cookie hash was let in to.
    func share(forBrowser hash: String) -> Share? {
        first { $0.admission?.browserHash == hash }
    }

    /// The share that let in the browser with this cookie hash and reached its
    /// time, in the moment before `markExpired` takes it out.
    func overdueShare(forBrowser hash: String) -> ShareID? {
        let current = now()
        return lock.withLock {
            shares.values.first { $0.admission?.browserHash == hash && $0.endsAt <= current }?.id
        }
    }

    /// Every live share, oldest first.
    func all() -> [Share] {
        let current = now()
        return lock.withLock { shares.keys.compactMap { live($0, at: current) } }
            .sorted { ($0.createdAt, $0.id.description) < ($1.createdAt, $1.id.description) }
    }

    /// The ends that are not on disk, so could come back after a restart.
    func endsNotSaved() -> [ShareID: Date] {
        lock.withLock { ended.filter { unsaved.contains($0.key) } }
    }

    /// Whether the file could not be read when it was last looked at. Nobody
    /// may watch then, but the shares in it are not over.
    var isUnreadable: Bool { lock.withLock { unreadable } }

    /// Whether this process holds the share `id`, or ended it itself.
    func isKnown(_ id: ShareID) -> Bool { lock.withLock { shares[id] != nil || ended[id] != nil } }

    // MARK: - The owner's changes

    /// Share the iPhone with `name` for `seconds`. The token of the link is
    /// returned once and not kept.
    ///
    /// - Throws: `ShareRules.Refusal`, or a state-file error; nothing is shared then.
    func add(name: String, lasting seconds: Int) throws -> (share: Share, token: String) {
        let name = try ShareRules.validName(name)
        let token = Self.newToken()
        var made: Share?
        try change { shares, current in
            let endsAt = try ShareRules.end(after: seconds, from: current)
            let live = shares.values.filter { ShareRules.isLive($0, at: current) }
            if let same = live.first(where: { ShareRules.sameName($0.name, name) }) {
                throw ShareRules.Refusal.nameInUse(same.name)
            }
            guard live.count < TimingConstants.sharingMaxShares else { throw ShareRules.Refusal.tooManyShares }
            let share = Share(id: ShareID(), name: name, createdAt: current, endsAt: endsAt,
                              links: [Self.link(token: token, at: current, shareEnd: endsAt)], admission: nil)
            shares[share.id] = share
            made = share
        }
        guard let made, isKept(made.id) else { throw ShareRules.Refusal.noSuchShare }
        return (made, token)
    }

    /// Make a new link for the share `id`. The links before it stop working;
    /// the browser already let in keeps watching until another one is.
    func newLink(for id: ShareID) throws -> (share: Share, token: String) {
        let token = Self.newToken()
        let share = try changeShare(id) { share, current in
            share.links = share.links.map(Self.cancelled)
            share.links.append(Self.link(token: token, at: current, shareEnd: share.endsAt))
            share.links = Array(share.links.suffix(TimingConstants.sharingLinksPerShare))
        }
        return (share, token)
    }

    /// Stop the link `hash` of the share `id`, if it was not used.
    func cancelLink(_ hash: String, of id: ShareID) throws {
        _ = try changeShare(id) { share, _ in
            share.links = share.links.map { $0.hash == hash ? Self.cancelled($0) : $0 }
        }
    }

    /// Let the browser `browserHash` in to the share `id` with its link `hash`.
    /// It takes the place of the browser let in before it. The cookie must be
    /// a fresh one: a browser let in to two shares has one cookie for each time.
    func admit(browserHash: String, label: String, link hash: String, to id: ShareID) throws -> Share {
        let label = TerminalText.clean(label, max: TimingConstants.sharingMaxNameCharacters)
        guard share(forBrowser: browserHash) == nil else { throw ShareRules.Refusal.linkNotUsable }
        return try changeShare(id) { share, current in
            guard ShareRules.canAdmit(link: hash, of: share, at: current) else {
                throw ShareRules.Refusal.linkNotUsable
            }
            share.links = share.links.map { link in
                guard link.hash == hash else { return Self.cancelled(link) }
                var spent = link
                spent.state = .spent
                return spent
            }
            share.admission = ShareAdmission(id: UUID(), browserHash: browserHash, label: label, admittedAt: current)
        }
    }

    /// Make the share `id` last `seconds` from now.
    func extend(_ id: ShareID, lasting seconds: Int) throws -> Share {
        try changeShare(id) { share, current in
            let endsAt = try ShareRules.end(after: seconds, from: current)
            guard endsAt > share.endsAt else { throw ShareRules.Refusal.notLater }
            share.endsAt = endsAt
        }
    }

    // MARK: - Ending

    /// End the shares `ids` in memory: from now on every check refuses them,
    /// also those this process has not read. Returns the ones it knew as live;
    /// whatever it returns, `saveEnds` must follow.
    func markEnded(_ ids: [ShareID]) -> [Share] {
        let current = now()
        return lock.withLock { ids.compactMap { end($0, at: current) } }
    }

    /// End every share, as `markEnded` does, also the ones only the file holds.
    func markAllEnded() -> [Share] {
        let current = now()
        return lock.withLock {
            stopsAsked += 1
            return Array(shares.keys).compactMap { end($0, at: current) }
        }
    }

    /// End the shares whose time is over. Ended, they stay ended when the clock is set back.
    func markExpired() -> [Share] {
        let current = now()
        return lock.withLock {
            shares.values.filter { !ShareRules.isLive($0, at: current) }.map(\.id).compactMap { end($0, at: current) }
        }
    }

    /// Write the ends marked so far; nothing is touched when there are none.
    ///
    /// - Parameter orRemoveFile: The owner ended something: when it cannot be
    ///   written the file is removed, which ends every share, because that is
    ///   better than one coming back. False for a share that only reached its
    ///   end, which must not cost the others theirs.
    func saveEnds(orRemoveFile: Bool) -> SaveOutcome {
        fileLock.withLock {
            guard lock.withLock({ stoppingAll || !unsaved.isEmpty }) else { return .saved }
            for _ in 0..<2 {
                do {
                    try changeHoldingFileLock { _, _ in }
                    return .saved
                } catch {
                    DebugLog.persist("sharing", "ends could not be saved: \(error)")
                }
            }
            return orRemoveFile ? removeFile() : .notSaved
        }
    }

    /// Remove the file, and end whoever was still in it. Under the directory's
    /// lock, so no other process can be between reading it and writing it back;
    /// without that lock when it cannot be had.
    private func removeFile() -> SaveOutcome {
        do {
            do {
                try OAuthStateFile.withExclusiveLock(in: directory) { try PrivateFile.remove(path: path) }
            } catch is OAuthStateFile.StateError {
                try PrivateFile.remove(path: path)
            }
        } catch {
            DebugLog.persist("sharing", "removing the shares file: \(error)")
            // Removed but not flushed is removed: everyone did end.
            guard OAuthStateFile.stamp(of: path) == nil else { return .notSaved }
        }
        let current = now()
        return lock.withLock {
            let others = Array(shares.keys).compactMap { end($0, at: current) }
            unsaved = []
            unreadable = false
            stopsWritten = stopsAsked
            stamp = nil
            return .everyoneEnded(others.sorted { ($0.createdAt, $0.id.description) < ($1.createdAt, $1.id.description) })
        }
    }

    // MARK: - The other process

    /// Re-read the file if another process changed it, at most once per
    /// `reloadInterval`. Returns the shares it ended, all of them when the
    /// file can no longer be read: whoever is watching them must be cut off.
    /// A browser replaced, or an end moved, is not in the list: ask `end(for:)`
    /// for each guest connected.
    func noticeExternalChanges() -> [Share] {
        fileLock.withLock {
            let looked = uptime()
            let (due, known, missed) = lock.withLock { () -> (Bool, OAuthStateFile.Stamp?, [Share]) in
                let missed = vanished
                vanished = []
                guard looked - lastLook >= reloadInterval else { return (false, stamp, missed) }
                lastLook = looked
                return (true, stamp, missed)
            }
            guard due else { return missed }
            let found = OAuthStateFile.stamp(of: path)
            // One that could not be read has no stamp, and neither has one that is gone.
            guard found != known || isUnreadable else { return missed }
            do {
                let read = try SharingStateFile.readShares(from: path)
                return missed + lock.withLock {
                    unreadable = false
                    return replace(with: read.shares, stamp: found)
                }
            } catch {
                if !isUnreadable { DebugLog.persist("sharing", "shares.json could not be re-read; every guest is refused: \(error)") }
                // No stamp, so the file is read again as soon as it can be.
                return missed + lock.withLock {
                    unreadable = true
                    return replace(with: [], stamp: nil)
                }
            }
        }
    }

    // MARK: - Under `lock`

    private func live(_ id: ShareID, at current: Date) -> Share? {
        guard let share = shares[id], ShareRules.isLive(share, at: current) else { return nil }
        return share
    }

    private func end(_ id: ShareID, at current: Date) -> Share? {
        if ended[id] == nil {
            ended[id] = current
            unsaved.insert(id)
        }
        return shares.removeValue(forKey: id)
    }

    /// Take `read` as the live shares, without those ended here. Returns the ones that are gone.
    private func replace(with read: [Share], stamp found: OAuthStateFile.Stamp?) -> [Share] {
        let before = shares
        shares = stoppingAll ? [:] : Self.byID(read.filter { ended[$0.id] == nil })
        stamp = found
        // An ended share found in a file again is to be written out of it again.
        unsaved.formUnion(read.map(\.id).filter { ended[$0] != nil })
        return before.values.filter { shares[$0.id] == nil }
    }

    // MARK: - Changes

    private func first(where matches: (Share) -> Bool) -> Share? {
        let current = now()
        return lock.withLock { shares.values.first { ShareRules.isLive($0, at: current) && matches($0) } }
    }

    /// Whether the share `id` is still live in memory: an End can land while its change is written.
    private func isKept(_ id: ShareID) -> Bool {
        lock.withLock { shares[id] != nil }
    }

    private func changeShare(_ id: ShareID, _ body: (inout Share, Date) throws -> Void) throws -> Share {
        var changed: Share?
        try change { shares, current in
            guard var share = shares[id], ShareRules.isLive(share, at: current) else {
                throw ShareRules.Refusal.noSuchShare
            }
            try body(&share, current)
            shares[id] = share
            changed = share
        }
        guard let changed, isKept(id) else { throw ShareRules.Refusal.noSuchShare }
        return changed
    }

    private func change(_ body: (inout [ShareID: Share], Date) throws -> Void) throws {
        try fileLock.withLock { try changeHoldingFileLock(body) }
    }

    /// Read the file, drop what ended here, apply `body`, write. Memory takes
    /// the result only once it is on disk, and never a share ended meanwhile.
    /// `body` is given the time once the locks are held, so waiting for them
    /// makes nothing last longer.
    private func changeHoldingFileLock(_ body: (inout [ShareID: Share], Date) throws -> Void) throws {
        try OAuthStateFile.withExclusiveLock(in: directory) {
            let read = try SharingStateFile.readShares(from: path).shares
            let current = now()
            let (gone, stops, unseen) = lock.withLock { () -> (Set<ShareID>, Int, [Share]) in
                // Stopping all ends what the file holds too, before anything is added.
                let unseen = stoppingAll ? read.filter { ended[$0.id] == nil } : []
                unseen.forEach { _ = end($0.id, at: current) }
                return (Set(ended.keys), stopsAsked, unseen)
            }
            var next = Self.byID(read.filter { !gone.contains($0.id) })
            let onDisk = Set(next.keys)
            try body(&next, current)
            let ordered = next.values.sorted { $0.id.description < $1.id.description }
            try OAuthStateFile.write(SharesFile(shares: ordered), to: path)
            let found = OAuthStateFile.stamp(of: path)
            lock.withLock {
                // What ended while this was written is in the file, so it stays unsaved.
                unsaved = unsaved.filter { next[$0] != nil || !gone.contains($0) }
                stopsWritten = stops
                unreadable = false
                let missing = replace(with: ordered, stamp: found)
                vanished += unseen + missing.filter { !onDisk.contains($0.id) && ended[$0.id] == nil }
            }
        }
    }

    // MARK: - Values

    private static func byID(_ shares: [Share]) -> [ShareID: Share] {
        Dictionary(shares.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    }

    private static func newToken() -> String {
        OAuthSecret.base64URL(OAuthSecret.randomBytes(TimingConstants.oauthApprovalBrowserBytes))
    }

    private static func link(token: String, at current: Date, shareEnd: Date) -> ShareLink {
        ShareLink(hash: OAuthSecret.hash(token), madeAt: current,
                  expiresAt: ShareRules.linkEnd(from: current, shareEnd: shareEnd), state: .unused)
    }

    private static func cancelled(_ link: ShareLink) -> ShareLink {
        guard link.state == .unused else { return link }
        var stopped = link
        stopped.state = .cancelled
        return stopped
    }
}
