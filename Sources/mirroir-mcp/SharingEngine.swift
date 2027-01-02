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
    let desk: GuestAdmissionDesk
    let now: @Sendable () -> Date
    private let cutWait: TimeInterval

    private let lock = NSLock()
    private weak var connections: (any GuestConnections)?
    private var budgets: [ShareID: GuestRequestBudget] = [:]
    private var hook: (@Sendable () -> Void)?

    /// - Parameter isServe: This process shows the iPhone. A command that runs
    ///   without serve has no connection, and leaves open visits alone.
    convenience init(directory: String = SharingStateFile.defaultDirectory, isServe: Bool) {
        self.init(registry: ShareRegistry(directory: directory),
                  log: ShareLog(directory: directory, isServe: isServe))
    }

    init(registry: ShareRegistry, log: ShareLog, desk: GuestAdmissionDesk = GuestAdmissionDesk(),
         now: @escaping @Sendable () -> Date = { Date() }, cutWait: TimeInterval = TimingConstants.sharingCutWaitSeconds) {
        self.registry = registry
        self.log = log
        self.desk = desk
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

    /// Run `hook` after anything on the list may have changed. One hook: a new one replaces the last.
    func onChange(_ hook: @escaping @Sendable () -> Void) { lock.withLock { self.hook = hook } }

    func changed() { lock.withLock { hook }?() }

    // MARK: - Watching

    /// What a connection of `guest` from `address` is: it may watch for as long as the share lets this browser.
    func watcher(for guest: GuestIdentity, from address: String?, page: String?) -> GuestWatcher {
        GuestWatcher(
            identity: guest, page: page, mayWatch: { [registry] in registry.end(for: guest) != nil },
            budget: budget(of: guest.share),
            joined: { [log, weak self] connection, replaced in
                log.connected(guest.share, connection: connection, replacing: replaced, from: address)
                self?.changed()
            },
            left: { [log, weak self] connection in
                log.disconnected(guest.share, connection: connection)
                self?.changed()
            })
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
        changed()
        return made
    }

    /// Make a new link; the ones before it stop working.
    func newLink(for id: ShareID) throws -> (share: Share, token: String) {
        let made = try registry.newLink(for: id)
        desk.linksReplaced(of: id)
        log.add(.linkMade, to: made.share)
        changed()
        return made
    }

    /// Make the share last `seconds` from now.
    func extend(_ id: ShareID, lasting seconds: Int) throws -> Share {
        let share = try registry.extend(id, lasting: seconds)
        log.add(.moreTime(until: share.endsAt), to: share)
        changed()
        return share
    }

    /// Let a browser in with the link `hash`. The browser before it is cut
    /// now, whether or not this one ever connects.
    func admit(browserHash: String, label: String, link hash: String, to id: ShareID) throws -> Share {
        let share = try registry.admit(browserHash: browserHash, label: label, link: hash, to: id)
        cut([id])
        desk.linksReplaced(of: id)
        log.add(.admitted(browser: share.admission?.label ?? ""), to: share)
        changed()
        return share
    }

    // MARK: - Ending

    /// End the share `id`. Ending it again tries once more to save an end that was not. Nil for no such share.
    func end(_ id: ShareID, from place: Place) -> ShareEndResult? {
        let ending = log.record(id)?.ending
        // One that reached its end time cannot come back, so nobody else's share is risked to save that.
        if let ending, registry.share(id) == nil, ending.cause == .time || registry.endsNotSaved()[id] == nil {
            return result(.alreadyEnded, [id], others: [], wereWatching: [])
        }
        let unread = onlyInLog()
        if let unread, ending == nil, !unread.contains(id) { return nil }
        let wereWatching = connected([id])
        let marked = registry.markEnded([id])
        let result = finish([id], marked, unread: unread, wereWatching, from: place)
        return result.shares.isEmpty ? nil : result
    }

    /// End every share, and try again to save every end that was not.
    func endAll(from place: Place) -> ShareEndResult {
        let wereWatching = connected(registry.all().map(\.id))
        let unsaved = registry.endsNotSaved().keys.filter { log.record($0)?.ending?.cause != .time }
        let unread = onlyInLog()
        let marked = registry.markAllEnded()
        _ = registry.markEnded(unread ?? [])
        return finish(marked.map(\.id) + unsaved + (unread ?? []), marked, unread: unread, wereWatching, from: place)
    }

    /// The shares that are not over while the list cannot be read: only the log names them then. Nil when it can.
    private func onlyInLog() -> [ShareID]? { registry.isUnreadable ? log.notOver() : nil }

    /// Cut, log and save what is already over in memory.
    private func finish(_ ids: [ShareID], _ marked: [Share], unread: [ShareID]?, _ wereWatching: Set<ShareID>,
                        from place: Place) -> ShareEndResult {
        let wasUnreadable = unread != nil
        // First in memory, so that a page that asks why it was cut is told.
        close(marked, cause: place.cause)
        close(unread: (unread ?? []).filter(ids.contains), cause: place.cause)
        cut(ids)
        defer { changed() }
        switch registry.saveEnds(orRemoveFile: true) {
        case .saved: return result(.ended, ids, others: [], wereWatching: wereWatching)
        case .notSaved: return result(.notSaved, ids, others: [], wereWatching: wereWatching, wasUnreadable: wasUnreadable)
        case .everyoneEnded(let others):
            let watching = connected(others.map(\.id))
            close(others, cause: .listRemoved)
            let rest = (unread ?? []).filter { !ids.contains($0) }
            close(unread: rest, cause: .listRemoved)
            cut(others.map(\.id))
            return result(.everyoneEnded, ids, others: others.map(\.id) + rest, wereWatching: wereWatching.union(watching),
                          wasUnreadable: wasUnreadable)
        }
    }

    private func result(_ outcome: ShareEndResult.Outcome, _ ids: [ShareID], others: [ShareID],
                        wereWatching: Set<ShareID>, wasUnreadable: Bool = false) -> ShareEndResult {
        let isClosed = log.waitUntilDisconnected(ids + others, atMost: cutWait)
        if outcome != .alreadyEnded { log.save() }
        let current = now()
        let ended = { (ids: [ShareID]) in
            ids.compactMap { self.log.record($0) }.compactMap { EndedShare($0, at: current) }
        }
        return ShareEndResult(outcome: outcome, shares: ended(ids), others: ended(others),
                              wereWatching: wereWatching, isStillClosing: !isClosed, wasUnreadable: wasUnreadable)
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
        forget(shares.map(\.id))
    }

    private func close(unread ids: [ShareID], cause: ShareEnding.Cause) {
        log.end(ids, at: now(), cause: cause)
        forget(ids)
    }

    private func forget(_ ids: [ShareID]) {
        desk.ended(ids)
        lock.withLock { ids.forEach { budgets[$0] = nil } }
    }

    // MARK: - Every second

    /// End what reached its time, notice what another process changed, and keep the log up to date.
    func tick() {
        expire()
        let wasUnreadable = registry.isUnreadable
        let gone = registry.noticeExternalChanges()
        let areOver = !gone.isEmpty && !registry.isUnreadable
        if areOver { close(gone, cause: .unknown) }
        cut(gone.map(\.id))
        // Another process that ended them wrote how in the log, which a save takes over.
        if areOver { log.save() }
        matchLog()
        log.tick()
        if desk.tick() || !gone.isEmpty || registry.isUnreadable != wasUnreadable { changed() }
    }

    /// End what reached its time in `directory` and forget what is too old, now and then again and again, for a process that runs for weeks and that
    /// nobody asks about sharing. It goes on until the timer is cancelled; nothing else needs to hold it.
    @discardableResult
    static func forgetOldRegularly(
        in directory: String = SharingStateFile.defaultDirectory, every seconds: Int = TimingConstants.sharingForgetSeconds
    ) -> any DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "mirroir.serve.share-log", qos: .utility))
        // By the clock on the wall: a Mac that slept does it when it wakes.
        timer.schedule(wallDeadline: .now(), repeating: .seconds(seconds))
        // Read again each time: another process may have written it. Holding the timer keeps it going.
        timer.setEventHandler {
            SharingEngine(directory: directory, isServe: false).log.forgetOld()
            withExtendedLifetime(timer) {}
        }
        timer.resume()
        return timer
    }

    private func expire() {
        let over = registry.markExpired()
        guard !over.isEmpty else { return }
        close(over, cause: .time)
        cut(over.map(\.id))
        // Before they leave the list: it alone holds the hashes by which the guest is recognised and told.
        log.save()
        _ = registry.saveEnds(orRemoveFile: false)
        changed()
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
}
