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
// ABOUTME: The one object that changes sharing: makes shares, lets browsers in, ends shares, and runs once a second.
// ABOUTME: An end counts in memory first, then cuts the picture, then is saved, so no slow disk keeps a guest watching.

import Foundation
import HelperLib

/// Ties the live shares, the open connections and the history together.
///
/// It holds no lock while it calls them. The registry's lock is the innermost:
/// the hub and the log ask it under theirs, and it calls nobody.
final class SharingEngine: @unchecked Sendable {
    // @unchecked Sendable: every mutable property is guarded by `lock`.

    /// Where the owner ended a share.
    enum Place: Sendable {
        case mac, page

        var cause: ShareEnding.Cause { self == .mac ? .mac : .page }
    }

    let registry: ShareRegistry
    let log: ShareLog
    private let now: @Sendable () -> Date
    private let cutWait: TimeInterval

    private let lock = NSLock()
    private weak var connections: (any GuestConnections)?
    private var budgets: [ShareID: GuestRequestBudget] = [:]

    /// - Parameter isServe: This process shows the iPhone. A command that runs
    ///   without serve has no connection, and leaves open visits alone.
    /// - Throws: what `ShareRegistry` throws for a list it cannot read.
    convenience init(directory: String = SharingStateFile.defaultDirectory, isServe: Bool) throws {
        self.init(registry: try ShareRegistry(directory: directory),
                  log: ShareLog(directory: directory, isServe: isServe))
    }

    init(registry: ShareRegistry, log: ShareLog, now: @escaping @Sendable () -> Date = { Date() },
         cutWait: TimeInterval = TimingConstants.sharingCutWaitSeconds) {
        self.registry = registry
        self.log = log
        self.now = now
        self.cutWait = cutWait
        // First those whose time came while nothing ran, so that they are not taken for missing ones.
        expire()
        matchLog()
    }

    /// Where the guests are connected. Set before the first one can be.
    func watch(_ connections: any GuestConnections) {
        lock.withLock { self.connections = connections }
    }

    // MARK: - Watching

    /// What a connection of `guest` from `address` is: it may watch for as long as the share lets this browser.
    func watcher(for guest: GuestIdentity, from address: String?) -> GuestWatcher {
        GuestWatcher(
            identity: guest, mayWatch: { [registry] in registry.end(for: guest) != nil },
            budget: budget(of: guest.share),
            joined: { [log] connection, replaced in
                log.connected(guest.share, connection: connection, replacing: replaced, from: address)
            },
            left: { [log] connection in log.disconnected(guest.share, connection: connection) })
    }

    /// One budget for a share as long as it lives, so that connecting again gives nothing back.
    private func budget(of share: ShareID) -> GuestRequestBudget {
        let isLive = registry.share(share) != nil
        return lock.withLock {
            if let known = budgets[share] { return known }
            let budget = GuestRequestBudget()
            if isLive { budgets[share] = budget }
            return budget
        }
    }

    // MARK: - The owner's changes, at the Mac only

    /// Share the iPhone with `name`. The token goes into the link and is not kept.
    func share(with name: String, lasting seconds: Int) throws -> (share: Share, token: String) {
        let made = try registry.add(name: name, lasting: seconds)
        _ = log.match(registry.all(), isKnown: registry.isKnown)
        log.save()
        return made
    }

    /// Make a new link; the ones before it stop working.
    func newLink(for id: ShareID) throws -> (share: Share, token: String) {
        let made = try registry.newLink(for: id)
        log.add(.linkMade, to: made.share)
        return made
    }

    /// Make the share last `seconds` from now.
    func extend(_ id: ShareID, lasting seconds: Int) throws -> Share {
        let share = try registry.extend(id, lasting: seconds)
        log.add(.moreTime(until: share.endsAt), to: share)
        return share
    }

    /// Let a browser in with the link `hash`. The browser before it is cut
    /// now, whether or not this one ever connects.
    func admit(browserHash: String, label: String, link hash: String, to id: ShareID) throws -> Share {
        let share = try registry.admit(browserHash: browserHash, label: label, link: hash, to: id)
        cut([id])
        log.add(.admitted(browser: share.admission?.label ?? ""), to: share)
        return share
    }

    // MARK: - Ending

    /// End the share `id`. Ending it again tries once more to save an end that was not. Nil for no such share.
    func end(_ id: ShareID, from place: Place) -> ShareEndResult? {
        if let over = log.record(id), over.ending != nil, registry.share(id) == nil, registry.endsNotSaved()[id] == nil {
            return result(.alreadyEnded, [id], others: [], wereWatching: [])
        }
        let wereWatching = connected([id])
        let marked = registry.markEnded([id])
        let result = finish([id], marked, wereWatching, from: place)
        return result.shares.isEmpty ? nil : result
    }

    /// End every share, and try again to save every end that was not.
    func endAll(from place: Place) -> ShareEndResult {
        let wereWatching = connected(registry.all().map(\.id))
        let unsaved = registry.endsNotSaved().keys
        let marked = registry.markAllEnded()
        return finish(marked.map(\.id) + unsaved, marked, wereWatching, from: place)
    }

    /// Cut, log and save what is already over in memory.
    private func finish(_ ids: [ShareID], _ marked: [Share], _ wereWatching: Set<ShareID>,
                        from place: Place) -> ShareEndResult {
        cut(ids)
        close(marked, cause: place.cause)
        switch registry.saveEnds(orRemoveFile: true) {
        case .saved: return result(.ended, ids, others: [], wereWatching: wereWatching)
        case .notSaved: return result(.notSaved, ids, others: [], wereWatching: wereWatching)
        case .everyoneEnded(let others):
            let watching = connected(others.map(\.id))
            cut(others.map(\.id))
            close(others, cause: .listRemoved)
            return result(.everyoneEnded, ids, others: others.map(\.id), wereWatching: wereWatching.union(watching))
        }
    }

    private func result(_ outcome: ShareEndResult.Outcome, _ ids: [ShareID], others: [ShareID],
                        wereWatching: Set<ShareID>) -> ShareEndResult {
        let isClosed = log.waitUntilDisconnected(ids + others, atMost: cutWait)
        if outcome != .alreadyEnded { log.save() }
        let current = now()
        let ended = { (ids: [ShareID]) in
            ids.compactMap { self.log.record($0) }.compactMap { EndedShare($0, at: current) }
        }
        return ShareEndResult(outcome: outcome, shares: ended(ids), others: ended(others),
                              wereWatching: wereWatching, isStillClosing: !isClosed)
    }

    private func connected(_ ids: [ShareID]) -> Set<ShareID> { Set(ids.filter(log.isConnected)) }

    private func cut(_ ids: [ShareID]) {
        guard let connections = lock.withLock({ self.connections }) else { return }
        ids.forEach { connections.cutGuests(of: $0) }
    }

    /// Write in the log that `shares` are over, and forget what was kept for them.
    private func close(_ shares: [Share], cause: ShareEnding.Cause) {
        let current = now()
        for share in shares {
            log.end(share, ShareEnding(at: cause == .time ? share.endsAt : current, cause: cause))
        }
        lock.withLock { shares.forEach { budgets[$0.id] = nil } }
    }

    // MARK: - Every second

    /// End what reached its time, notice what another process changed, and keep the log up to date.
    func tick() {
        expire()
        let gone = registry.noticeExternalChanges()
        cut(gone.map(\.id))
        if !gone.isEmpty, !registry.isUnreadable {
            // Another process that ended them wrote how in the log.
            log.save()
            close(gone, cause: .unknown)
        }
        matchLog()
        log.tick()
    }

    private func expire() {
        let over = registry.markExpired()
        guard !over.isEmpty else { return }
        cut(over.map(\.id))
        close(over, cause: .time)
        _ = registry.saveEnds(orRemoveFile: false)
    }

    /// A share the log knows to be over never comes back, as after an end that
    /// could not be saved in the list but could in the log.
    private func matchLog() {
        // Shares that cannot be read are not over, and are still in the log as live.
        guard !registry.isUnreadable else { return }
        let back = log.match(registry.all(), isKnown: registry.isKnown)
        guard !back.isEmpty else { return }
        _ = registry.markEnded(back)
        cut(back)
        _ = registry.saveEnds(orRemoveFile: false)
    }

    // MARK: - The list

    /// What the owner is shown, everywhere.
    func list() -> SharingList {
        let current = now()
        let records = Dictionary(log.all().map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let notSaved = registry.endsNotSaved()
        let live = registry.all().map { share -> SharedWith in
            let record = records[share.id] ?? ShareRecord(share)
            let state: SharedWith.State = record.visits.connectedSince.map { .watching(since: $0) }
                ?? .notWatching(lastSeen: record.visits.lastSeen)
            return SharedWith(id: share.id, name: share.name, createdAt: share.createdAt, endsAt: share.endsAt,
                              state: state, browser: share.admission?.label, admittedAt: share.admission?.admittedAt,
                              figures: ShareFigures(record, at: current))
        }
        // One that reached its end time cannot come back, whatever the file holds.
        let unsaved = notSaved.keys.compactMap { records[$0] }.compactMap { record -> SharedWith? in
            guard let ending = record.ending, ending.cause != .time else { return nil }
            return SharedWith(id: record.id, name: record.name, createdAt: record.createdAt, endsAt: record.endsAt,
                              state: .endNotSaved(at: ending.at), browser: nil, admittedAt: nil,
                              figures: ShareFigures(record, at: current))
        }
        let shown = Set(unsaved.map(\.id))
        return SharingList(at: current, shares: live + unsaved,
                           ended: records.values.filter { !shown.contains($0.id) }
                               .compactMap { EndedShare($0, at: current) },
                           isUnreadable: registry.isUnreadable)
    }
}
