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
// ABOUTME: Tests the words for a share: times, spans, states, warnings, and what an End did.
// ABOUTME: Each text is compared whole, because the same words are on the owner's page, in the menu and in the terminal.

import XCTest
@testable import mirroir_mcp

final class SharingTextTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_798_727_525) // 2026-12-31 14:32:05 UTC
    private var clock: SharingText.Clock { SharingText.Clock(now: now, timeZone: TimeZone(identifier: "UTC") ?? .current) }

    private func share(_ state: SharedWith.State, trouble: GuestTrouble? = nil, link: SharedWith.Link = .none,
                       admitted: Date? = nil, refusedAgo: TimeInterval? = nil, takenAgo: TimeInterval? = nil) -> SharedWith {
        var record = ShareRecord(Share(id: ShareID(), name: "Robin", createdAt: now, endsAt: now, links: []))
        if let refusedAgo {
            record.refusedCount = 2
            record.lastRefusedAt = now.addingTimeInterval(-refusedAgo)
        }
        record.takenOverAt = takenAgo.map { now.addingTimeInterval(-$0) }
        return SharedWith(id: record.id, name: "Robin", createdAt: now, endsAt: now.addingTimeInterval(3_600), state: state,
                          browser: nil, admittedAt: admitted, link: link, waiting: nil, trouble: trouble,
                          figures: ShareFigures(record, at: now))
    }

    func testTimesAreReadAsTodayTomorrowOrADate() {
        XCTAssertEqual(clock.text(now.addingTimeInterval(3_600)), "today, 15:32")
        XCTAssertEqual(clock.text(now.addingTimeInterval(86_400)), "tomorrow, 14:32")
        XCTAssertEqual(clock.text(now.addingTimeInterval(4 * 86_400)), "Jan 4, 14:32")
        XCTAssertEqual(clock.text(now, seconds: true), "today, 14:32:05")
        XCTAssertEqual([0, 59, 60, 3_600, 11_880, 86_400, 97_200].map(SharingText.span),
                       ["less than a minute", "less than a minute", "1 min", "1 h", "3 h 18 min", "1 day", "1 day 3 h"])
    }

    func testEachStateHasItsWords() {
        let states = [share(.endNotSaved(at: now)), share(.watching(since: now)), share(.notWatching(lastSeen: nil)),
                      share(.notWatching(lastSeen: now), admitted: now),
                      share(.notWatching(lastSeen: nil), link: .usable(until: now))]
        XCTAssertEqual(states.map(SharingText.state),
                       ["Ended, not saved", "Watching now", "Needs a new link", "Not watching now", "Not let in yet"])
        XCTAssertEqual(states.map { SharingText.since($0, clock) },
                       ["ended today, 14:32:05", "since today, 14:32", "never let in", "last seen today, 14:32",
                        "the link works until today, 14:32"])
    }

    func testWarningsLastADay() {
        XCTAssertEqual(SharingText.warnings(share(.watching(since: now), refusedAgo: 3_600, takenAgo: 60), clock),
                       ["2 refused attempts, last today, 13:32", "another connection took over, today, 14:31"])
        XCTAssertEqual(SharingText.warnings(share(.watching(since: now), refusedAgo: 90_000, takenAgo: 90_000), clock), [])
        XCTAssertEqual(SharingText.warnings(share(.endNotSaved(at: now), refusedAgo: 1), clock),
                       ["after a restart, Robin could come back"])
        XCTAssertEqual(SharingText.warnings(share(.notWatching(lastSeen: nil), trouble: .tooManyWrongCodes), clock),
                       ["too many wrong codes; the link is cancelled"])
    }

    func testAnEndThatIsNotSavedSaysWhatCouldHappen() {
        func result(_ outcome: ShareEndResult.Outcome) -> ShareEndResult {
            ShareEndResult(outcome: outcome, shares: [], others: [], wereWatching: [], isStillClosing: false,
                           wasUnreadable: false)
        }
        XCTAssertTrue(SharingText.ended(result(.notSaved), asked: "Robin").contains("after a restart, Robin could come back"))
        XCTAssertTrue(SharingText.ended(result(.everyoneEnded), asked: "Robin")
            .hasPrefix("Everyone's share ended, not only Robin's."))
        XCTAssertEqual(SharingText.ended(result(.alreadyEnded), asked: "Robin"), "Robin's share was already over.")
    }

    func testNobodyIsWaitedForOnAShareWhoseEndIsNotSaved() {
        var shown: [String] = []
        let code = ShareAdmitPrompt.run(share(.endNotSaved(at: now)), ShareAdmitPrompt.Terminal(
            next: { .inputClosed }, show: { shown.append($0) }, discardTyped: {}, look: { nil }, refuse: { _ in }))
        XCTAssertEqual(code, 1)
        XCTAssertEqual(shown, ["Robin's share has ended."])
    }
}
