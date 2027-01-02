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
// ABOUTME: The one list of shares that the app, the terminal, the commands and the sharing page show, in one order.
// ABOUTME: Pure values: no link, code, cookie or hash is in them, so they can be sent over the local socket.

import Foundation
import HelperLib

/// One share on the list: live, or over with an end that is not saved.
struct SharedWith: Codable, Equatable, Sendable {
    enum State: Codable, Equatable, Sendable {
        /// Over, but it could come back after a restart.
        case endNotSaved(at: Date)
        case watching(since: Date)
        case notWatching(lastSeen: Date?)
    }

    /// Whether somebody can still join.
    enum Link: Codable, Equatable, Sendable {
        case usable(until: Date)
        /// Used, cancelled, or too old.
        case none
    }

    let id: ShareID
    let name: String
    let createdAt: Date
    let endsAt: Date
    let state: State
    /// What the browser let in says it is.
    let browser: String?
    let admittedAt: Date?
    let link: Link
    /// A browser that waits to be let in.
    let waiting: GuestWaiting?
    /// Why the last link lets nobody in.
    let trouble: GuestTrouble?
    let figures: ShareFigures

    /// It is over, and only its end is not saved.
    var isOver: Bool {
        if case .endNotSaved = state { return true }
        return false
    }

    var isWatching: Bool {
        if case .watching = state { return true }
        return false
    }

    /// Nobody can watch or join until the owner makes a new link.
    var needsNewLink: Bool {
        !isOver && link == .none && admittedAt == nil
    }

    /// Lower comes first.
    fileprivate var rank: Int {
        switch state {
        case .endNotSaved: return 0
        case .watching: return 1
        case .notWatching: return waiting == nil ? 3 : 2
        }
    }
}

/// The figures of a share, live or over.
struct ShareFigures: Codable, Equatable, Sendable {
    /// How long a page was open, looked at or not.
    let seconds: Int
    let visits: Int
    let refused: Int
    /// The wrong codes among them, of those its log still holds.
    let wrongCodes: Int
    let lastRefusedAt: Date?
    let takenOverAt: Date?
    let address: String?
    /// When `seconds` was counted, while a page is open; nil when none is.
    let countedAt: Date?

    init(_ record: ShareRecord, at now: Date) {
        seconds = Int(record.visits.seconds(at: now))
        countedAt = record.visits.isConnected ? now : nil
        visits = record.visits.count
        refused = record.refusedCount
        wrongCodes = record.events.count { $0.kind == .wrongCode }
        lastRefusedAt = record.lastRefusedAt
        takenOverAt = record.takenOverAt
        address = record.address
    }

    /// `seconds` with the time since they were counted: nothing is sent while a guest only watches.
    func seconds(at now: Date) -> Int { seconds + (countedAt.map { max(0, Int(now.timeIntervalSince($0))) } ?? 0) }
}

/// One share that is over.
struct EndedShare: Codable, Equatable, Sendable {
    let id: ShareID
    let name: String
    let endsAt: Date
    let ending: ShareEnding
    let figures: ShareFigures

    /// Nil for a record of a share that is live.
    init?(_ record: ShareRecord, at now: Date) {
        guard let ending = record.ending else { return nil }
        id = record.id
        name = record.name
        endsAt = record.endsAt
        self.ending = ending
        figures = ShareFigures(record, at: now)
    }
}

/// Everything shown of sharing at one moment.
struct SharingList: Codable, Equatable, Sendable {
    let at: Date
    /// Ends not saved first, then who is watching, then who waits, then who was seen last.
    let shares: [SharedWith]
    /// The last ended first.
    let ended: [EndedShare]
    /// The list of shares could not be read: nobody may watch until it can.
    let isUnreadable: Bool

    init(at now: Date, shares: [SharedWith], ended: [EndedShare], isUnreadable: Bool) {
        at = now
        self.shares = shares.sorted(by: Self.comesFirst)
        let newestFirst = ended.sorted { ($1.ending.at, $0.id.description) < ($0.ending.at, $1.id.description) }
        self.ended = Array(newestFirst.prefix(TimingConstants.sharingMaxEndedShown))
        self.isUnreadable = isUnreadable
    }

    private static func comesFirst(_ one: SharedWith, _ other: SharedWith) -> Bool {
        guard one.rank == other.rank else { return one.rank < other.rank }
        let (mine, its) = (lastSeen(one), lastSeen(other))
        guard mine == its else { return mine > its }
        return (one.createdAt, one.id.description) < (other.createdAt, other.id.description)
    }

    private static func lastSeen(_ share: SharedWith) -> Date {
        switch share.state {
        case .endNotSaved, .watching: return .distantPast
        case .notWatching(let lastSeen): return lastSeen ?? .distantPast
        }
    }
}

/// What an End or a Stop all did.
struct ShareEndResult: Codable, Equatable, Sendable {
    enum Outcome: String, Codable, Sendable {
        case ended
        /// The end could not be saved, so the list was removed and every share ended.
        case everyoneEnded
        /// The end holds until serve stops, and is on no disk.
        case notSaved
        /// It was over before; nothing changed.
        case alreadyEnded
    }

    let outcome: Outcome
    /// The shares asked for, with how each ended.
    let shares: [EndedShare]
    /// The others that ended with them.
    let others: [EndedShare]
    /// Those that were connected when they were ended.
    let wereWatching: Set<ShareID>
    /// A connection was not seen closed in time.
    let isStillClosing: Bool
    /// The list of shares could not be read, so only its removal could end them.
    let wasUnreadable: Bool
}
