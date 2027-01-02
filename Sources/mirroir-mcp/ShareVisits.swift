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
// ABOUTME: When a guest was connected: connections close together are one visit, and the time of each is added up.
// ABOUTME: Pure values. Times are passed in, and a clock set back never takes time away.

import Foundation
import HelperLib

/// One stay of a guest, short gaps included.
struct ShareVisit: Codable, Equatable, Sendable {
    let start: Date
    var end: Date
    /// How long a page was connected between the two.
    var seconds: TimeInterval = 0
    /// Nobody saw the end: serve stopped first, and this is the last time it saved.
    var isAbout = false
    /// Where it came from, as the relay reported it.
    var address: String?
}

/// The visits of one share: the figures of those that are over, and the one going on.
struct ShareVisits: Codable, Equatable, Sendable {
    /// Visits begun.
    private(set) var count = 0
    /// Time of the visits that are over.
    private(set) var finishedSeconds: TimeInterval = 0
    /// The visit that is going on, or that could still be joined by another connection.
    private(set) var current: ShareVisit?
    /// From when the connected time is not yet in `current`. Nil while nobody is connected.
    private(set) var countedUntil: Date?
    /// The end of the last visit that is over.
    private(set) var lastEnd: Date?

    private static let gap = TimeInterval(TimingConstants.sharingVisitGapSeconds)

    var isConnected: Bool { countedUntil != nil }

    /// When the visit going on began; nil while nobody is connected.
    var connectedSince: Date? { isConnected ? current?.start : nil }

    /// When somebody was last connected; nil when nobody ever was.
    var lastSeen: Date? { current?.end ?? lastEnd }

    /// Connected time so far, of every visit.
    func seconds(at now: Date) -> TimeInterval {
        finishedSeconds + (current?.seconds ?? 0) + (countedUntil.map { max(0, now.timeIntervalSince($0)) } ?? 0)
    }

    /// A connection opened. Returns the visit before it, if that one is now over.
    mutating func connected(at now: Date, from address: String?) -> ShareVisit? {
        let over = finish(at: now)
        if current == nil {
            current = ShareVisit(start: now, end: now, address: address)
            count += 1
        }
        if countedUntil == nil { countedUntil = now }
        return over
    }

    /// The last connection closed.
    mutating func disconnected(at now: Date) {
        count(until: now)
        countedUntil = nil
    }

    /// Bring the visit going on up to date, so that little is lost if serve stops.
    mutating func count(until now: Date) {
        guard let from = countedUntil, var visit = current else { return }
        visit.seconds += max(0, now.timeIntervalSince(from))
        visit.end = max(visit.end, now)
        current = visit
        countedUntil = now
    }

    /// Close the visit once it is too old to be joined. Returns it.
    mutating func finish(at now: Date) -> ShareVisit? {
        guard !isConnected, let visit = current, now.timeIntervalSince(visit.end) >= Self.gap else { return nil }
        return finishNow()
    }

    /// Close the visit, as when its share ended. Returns it.
    mutating func finishNow() -> ShareVisit? {
        guard let visit = current else { return nil }
        finishedSeconds += visit.seconds
        lastEnd = visit.end
        current = nil
        countedUntil = nil
        return visit
    }

    /// Close a visit read from the file of a serve that stopped while it was going on.
    mutating func finishAfterStop() -> ShareVisit? {
        if isConnected { current?.isAbout = true }
        return finishNow()
    }
}
