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
// ABOUTME: What the share log keeps of one share: its events, its visits, refused attempts, and how it ended.
// ABOUTME: Never a link, a code, a cookie, typed text or anything seen on the screen; hashes only once the share is over.

import Foundation
import HelperLib

/// How a share came to its end.
struct ShareEnding: Codable, Equatable, Sendable {
    enum Cause: String, Codable, Sendable {
        /// The owner ended it, at the Mac.
        case mac
        /// The owner ended it, on the sharing page.
        case page
        /// It reached its end time.
        case time
        /// Another share's end could not be saved, so the list was removed.
        case listRemoved
        /// It was no longer in the list, and nothing says why.
        case unknown
    }

    let at: Date
    let cause: Cause
    /// Nobody saw the end: `at` is the last time serve knew it was live.
    var isAbout = false
}

/// One line of a share's activity.
struct ShareEvent: Codable, Equatable, Sendable {
    enum Kind: Codable, Equatable, Sendable {
        case made(until: Date)
        case linkMade
        case linkOpened
        case wrongCode
        /// Two browsers opened one link; neither was let in.
        case twoBrowsers
        /// The owner refused the browser that was waiting.
        case refused
        case admitted(browser: String)
        case takenOver(sameAddress: Bool)
        case visit(ShareVisit)
        case moreTime(until: Date)
        case ended(ShareEnding)
    }

    let at: Date
    let kind: Kind
}

/// Everything kept about one share.
struct ShareRecord: Codable, Equatable, Sendable {
    let id: ShareID
    let name: String
    let createdAt: Date
    var endsAt: Date
    /// Newest last.
    var events: [ShareEvent] = []
    var visits = ShareVisits()
    /// Wrong codes, and uses of the link or the browser after the end.
    var refusedCount = 0
    var lastRefusedAt: Date?
    /// When another page took over from the one connected, last.
    var takenOverAt: Date?
    /// Where the last connection came from, as the relay reported it.
    var address: String?
    /// What the browser let in last says it is, and when that was: kept longer than the line that says so.
    var browser: String?
    var admittedAt: Date?
    var ending: ShareEnding?
    /// The hashes of its links and of its browser, kept once it is over so
    /// that they are told apart from unknown ones. They let nobody in.
    var linkHashes: [String] = []
    var browserHash: String?

    init(_ share: Share) {
        id = share.id
        name = share.name
        createdAt = share.createdAt
        endsAt = share.endsAt
        browser = share.admission?.label
        admittedAt = share.admission?.admittedAt
    }

    /// Add a line, and drop the oldest past what a share keeps.
    mutating func add(_ kind: ShareEvent.Kind, at now: Date) {
        if case .admitted(let browser) = kind { (self.browser, admittedAt) = (browser, now) }
        events.append(ShareEvent(at: now, kind: kind))
        events = Array(events.suffix(TimingConstants.sharingEventsPerShare))
    }

    /// The share is over: close its visit and keep what recognises its link and browser.
    mutating func end(_ ending: ShareEnding, hashesOf share: Share?) {
        guard self.ending == nil else { return }
        visits.count(until: ending.at)
        if let visit = visits.finishNow() { add(.visit(visit), at: visit.end) }
        self.ending = ending
        linkHashes = share?.links.map(\.hash) ?? []
        browserHash = share?.admission?.browserHash
        add(.ended(ending), at: ending.at)
    }
}

/// The persisted form of `share-log.json`.
struct ShareLogFile: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version = ShareLogFile.currentVersion
    var savedAt: Date
    var records: [ShareRecord]
}
