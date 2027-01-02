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
// ABOUTME: The history of sharing in share-log.json: who was connected and when, what was refused, and how each share ended.
// ABOUTME: Names, addresses and hashes leave together, a fixed time after the end. It decides nothing about who may watch.

import Foundation
import HelperLib

/// Session accumulator for the history of every share.
///
/// Memory is the truth while serve runs: a log that cannot be written is kept
/// and written as soon as it can be. `condition` guards memory and is never
/// held over a file, only over a question to the registry's memory;
/// `fileLock`, taken first, orders the writers.
final class ShareLog: @unchecked Sendable {
    // @unchecked Sendable: every mutable property is guarded by `condition`.

    /// How soon a change must be on disk.
    private enum Urgency: Int, Comparable {
        case none, withinAMinute, soon
        static func < (one: Urgency, other: Urgency) -> Bool { one.rawValue < other.rawValue }
    }

    private let directory: String
    private let path: String
    let retentionDays: Int
    private var retention: TimeInterval { TimeInterval(retentionDays) * 24 * 3_600 }
    private let now: @Sendable () -> Date

    private let fileLock = NSLock()
    private let condition = NSCondition()
    private var records: [ShareID: ShareRecord] = [:]
    /// The connections open now.
    private var connections: [ShareID: Set<UInt64>] = [:]
    /// Connections already replaced whose own joining is still to be reported.
    private var goneBeforeJoining: Set<UInt64> = []
    /// Whether the visits in it are this process's own.
    let isServe: Bool
    private var urgency = Urgency.none
    private var savedAt: Date
    private var saveFailed = false

    /// Load the log in `directory`. One that cannot be read is started again:
    /// it must never stop sharing, or serve.
    ///
    /// - Parameter isServe: Visits still open in the file belong to a serve
    ///   that stopped, and are closed. A command leaves them alone.
    init(directory: String = SharingStateFile.defaultDirectory, isServe: Bool,
         retentionDays: Int = EnvConfig.activityLogRetentionDays,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.isServe = isServe
        path = directory + "/" + SharingStateFile.logFileName
        self.retentionDays = max(1, retentionDays)
        self.now = now
        savedAt = now()
        guard let file = Self.read(path) else { return }
        records = Dictionary(file.records.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        savedAt = file.savedAt
        guard isServe else { return }
        for id in Array(records.keys) {
            guard let visit = records[id]?.visits.finishAfterStop() else { continue }
            records[id]?.add(.visit(visit), at: visit.end)
            urgency = .soon
        }
    }

    // MARK: - What happened

    /// Make the log agree with `live`, the shares that are live: add those it
    /// does not know, and end those it holds as live that are gone. Returns
    /// the live ones it knows to be over, which must be ended again.
    ///
    /// - Parameter isKnown: Asked under this log's lock: whether the registry
    ///   holds the share, or ended it itself and will say so here. `live` can
    ///   be older than a share made meanwhile, and must not end it.
    func match(_ live: [Share], isKnown: (ShareID) -> Bool) -> [ShareID] {
        let current = now()
        return condition.withLock {
            for share in live where records[share.id] == nil {
                var record = ShareRecord(share)
                record.add(.made(until: share.endsAt), at: share.createdAt)
                records[share.id] = record
                urgency = .soon
            }
            for (id, record) in records where record.ending == nil && !isKnown(id) {
                let reachedItsTime = record.endsAt <= current
                let ending = reachedItsTime ? ShareEnding(at: record.endsAt, cause: .time)
                    : ShareEnding(at: max(record.createdAt, min(savedAt, current)), cause: .unknown, isAbout: true)
                end(id, ending, hashesOf: nil)
            }
            return live.map(\.id).filter { records[$0]?.ending != nil }
        }
    }

    /// Add a line to `share`'s activity.
    func add(_ kind: ShareEvent.Kind, to share: Share) {
        let current = now()
        condition.withLock {
            var record = records[share.id] ?? ShareRecord(share)
            guard record.ending == nil else { return }
            record.endsAt = share.endsAt
            record.add(kind, at: current)
            if kind == .wrongCode { Self.countRefusal(&record, at: current) }
            records[share.id] = record
            urgency = .soon
        }
    }

    /// The link or the browser of a share that is over was used.
    func countRefused(_ id: ShareID) {
        let current = now()
        condition.withLock {
            guard var record = records[id] else { return }
            Self.countRefusal(&record, at: current)
            records[id] = record
            urgency = max(urgency, .withinAMinute)
        }
    }

    /// The share is over. `share` is what was live, for its hashes.
    func end(_ share: Share, _ ending: ShareEnding) {
        condition.withLock {
            if records[share.id] == nil { records[share.id] = ShareRecord(share) }
            end(share.id, ending, hashesOf: share)
        }
    }

    /// The shares `ids`, known from this log alone because the list cannot be read, are over.
    func end(_ ids: [ShareID], at current: Date, cause: ShareEnding.Cause) {
        condition.withLock {
            for id in ids {
                guard let endsAt = records[id]?.endsAt else { continue }
                end(id, endsAt <= current ? ShareEnding(at: endsAt, cause: .time) : ShareEnding(at: current, cause: cause),
                    hashesOf: nil)
            }
        }
    }

    /// A page of the share `id` joined, in place of the connection `replaced` if there was one.
    func connected(_ id: ShareID, connection: UInt64, replacing replaced: UInt64?, from address: String?) {
        let current = now()
        condition.withLock {
            // Two that join at the same moment may be reported in the other order.
            guard goneBeforeJoining.remove(connection) == nil else { return }
            connections[id, default: []].insert(connection)
            if let replaced, connections[id]?.remove(replaced) == nil { goneBeforeJoining.insert(replaced) }
            guard var record = records[id], record.ending == nil else { return }
            if let over = record.visits.connected(at: current, from: address) { record.add(.visit(over), at: over.end) }
            if replaced != nil { Self.takenOver(&record, from: address, at: current) }
            record.address = address ?? record.address
            records[id] = record
            urgency = .soon
        }
    }

    /// A page of the share `id` left.
    func disconnected(_ id: ShareID, connection: UInt64) {
        let current = now()
        condition.withLock {
            connections[id]?.remove(connection)
            guard connections[id]?.isEmpty == true else { return }
            connections[id] = nil
            condition.broadcast()
            records[id]?.visits.disconnected(at: current)
            urgency = .soon
        }
    }

    /// Wait until no page of `ids` is connected. False when one still is after `seconds`.
    func waitUntilDisconnected(_ ids: [ShareID], atMost seconds: TimeInterval) -> Bool {
        let deadline = Date(timeIntervalSinceNow: seconds)
        return condition.withLock {
            while ids.contains(where: { connections[$0] != nil }) {
                guard condition.wait(until: deadline) else { return !ids.contains { connections[$0] != nil } }
            }
            return true
        }
    }

    // MARK: - What is known

    /// Whether a page of the share `id` is connected.
    func isConnected(_ id: ShareID) -> Bool { condition.withLock { connections[id] != nil } }

    func record(_ id: ShareID) -> ShareRecord? { condition.withLock { records[id] } }

    /// The shares it does not know to be over.
    func notOver() -> [ShareID] { condition.withLock { records.values.filter { $0.ending == nil }.map(\.id) } }

    /// Every share known, live or over, in no order.
    func all() -> [ShareRecord] { condition.withLock { Array(records.values) } }

    /// The share that is over and had let in the browser with this cookie hash.
    func endedShare(forBrowser hash: String) -> ShareRecord? {
        condition.withLock { records.values.first { $0.ending != nil && $0.browserHash == hash } }
    }

    /// The share that is over and had this link.
    func endedShare(forLink hash: String) -> ShareRecord? {
        condition.withLock { records.values.first { $0.ending != nil && $0.linkHashes.contains(hash) } }
    }

    // MARK: - Every second

    /// Close visits that are over, forget what is too old, and save when it is time to.
    func tick() {
        let current = now()
        let due = condition.withLock { () -> Bool in
            for (id, record) in records {
                var next = record
                if let over = next.visits.finish(at: current) { next.add(.visit(over), at: over.end) }
                if next != record {
                    records[id] = next
                    urgency = .soon
                }
            }
            forget(at: current)
            if !connections.isEmpty { urgency = max(urgency, .withinAMinute) }
            // Set back, the clock must not put the next save off.
            let waited = abs(current.timeIntervalSince(savedAt)) >= TimeInterval(TimingConstants.sharingLogSaveSeconds)
            return saveFailed || urgency == .soon ? urgency != .none : urgency == .withinAMinute && waited
        }
        if due { save() }
    }

    /// Forget what is too old and write what changed, where nothing calls `tick`: serve without guests, a command,
    /// the app while serve is off.
    func forgetOld() {
        let current = now()
        let due = condition.withLock { () -> Bool in
            forget(at: current)
            return urgency == .soon
        }
        if due { save() }
    }

    /// Forget what is too old in `directory` now, then again and again, for a process that runs for weeks and that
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
            ShareLog(directory: directory, isServe: false).forgetOld()
            withExtendedLifetime(timer) {}
        }
        timer.resume()
        return timer
    }

    /// Write the log now. A failure keeps everything in memory for the next time.
    func save() {
        fileLock.withLock {
            do {
                try OAuthStateFile.withExclusiveLock(in: directory) {
                    let onDisk = Self.read(path)?.records ?? []
                    let file = condition.withLock { () -> ShareLogFile in
                        let current = now()
                        take(onDisk, at: current)
                        // Only what is connected here: after a crash, a visit in the file is not going on.
                        for id in connections.keys { records[id]?.visits.count(until: current) }
                        forget(at: current)
                        urgency = .none
                        return ShareLogFile(savedAt: current, records: records.values.sorted {
                            ($0.createdAt, $0.id.description) < ($1.createdAt, $1.id.description)
                        })
                    }
                    try OAuthStateFile.write(file, to: path)
                    condition.withLock {
                        savedAt = file.savedAt
                        saveFailed = false
                    }
                }
            } catch {
                let isFirst = condition.withLock { () -> Bool in
                    defer { saveFailed = true }
                    urgency = .soon
                    return !saveFailed
                }
                if isFirst { DebugLog.persist("sharing", "the share log could not be saved: \(error)") }
            }
        }
    }

    // MARK: - Under `condition`

    /// Take what another process wrote: shares unknown here, and the ends it knows about.
    private func take(_ onDisk: [ShareRecord], at current: Date) {
        for record in onDisk {
            guard let mine = records[record.id] else {
                records[record.id] = record
                continue
            }
            guard let ending = record.ending, mine.ending == nil || mine.ending?.cause == .unknown else { continue }
            if mine.ending == nil {
                end(record.id, ending, hashesOf: nil)
            } else {
                records[record.id]?.ending = ending
            }
            records[record.id]?.linkHashes = record.linkHashes
            records[record.id]?.browserHash = record.browserHash
        }
    }

    private func end(_ id: ShareID, _ ending: ShareEnding, hashesOf share: Share?) {
        records[id]?.end(ending, hashesOf: share)
        urgency = .soon
    }

    /// Drop shares that were over for the whole retention, and older lines of live ones.
    private func forget(at current: Date) {
        let oldest = current - retention
        for (id, record) in records {
            if let ending = record.ending, ending.at < oldest {
                records[id] = nil
                urgency = .soon
            } else if let first = record.events.first, first.at < oldest {
                records[id]?.events.removeAll { $0.at < oldest }
                urgency = .soon
            }
        }
    }

    /// Note that a page took over, once in a visit: reloading again and again must not fill the log.
    private static func takenOver(_ record: inout ShareRecord, from address: String?, at current: Date) {
        let isFirst = record.takenOverAt.map { $0 < record.visits.current?.start ?? current } ?? true
        if isFirst { record.add(.takenOver(sameAddress: address == record.address), at: current) }
        record.takenOverAt = current
    }

    private static func countRefusal(_ record: inout ShareRecord, at current: Date) {
        record.refusedCount += 1
        record.lastRefusedAt = current
    }

    /// The log at `path`; nil when there is none, or none this version can read.
    private static func read(_ path: String) -> ShareLogFile? {
        do {
            guard let file = try OAuthStateFile.read(ShareLogFile.self, from: path) else { return nil }
            guard file.version == ShareLogFile.currentVersion else {
                throw OAuthStateFile.StateError.malformed(path)
            }
            return file
        } catch {
            DebugLog.persist("sharing", "the share log could not be read and starts again: \(error)")
            return nil
        }
    }
}
