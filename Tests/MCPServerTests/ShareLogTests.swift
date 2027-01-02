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
// ABOUTME: Tests the history of sharing: visits and their gaps, what a crash loses, what leaves after 14 days.
// ABOUTME: Each test has its own directory and clock, and reads the real file back.

import HelperLib
import XCTest
@testable import mirroir_mcp

final class ShareLogTests: XCTestCase {

    private let clock = SharingClock()
    private let directory = SharingDirectory()
    private var file: String { directory.file(SharingStateFile.logFileName) }

    override func tearDownWithError() throws { try directory.remove() }

    private func log(isServe: Bool = true) -> ShareLog {
        let clock = clock
        return ShareLog(directory: directory.path, isServe: isServe, retentionDays: 14, now: { clock.now })
    }

    private func share(_ name: String = "Robin", days: Double = 30, links: [String] = ["link"]) -> Share {
        Share(id: ShareID(), name: name, createdAt: clock.now, endsAt: clock.now + days * 86_400,
              links: links.map { ShareLink(hash: $0, madeAt: clock.now, expiresAt: clock.now + 60, state: .unused) },
              admission: ShareAdmission(id: UUID(), browserHash: "browser-" + name, label: "Safari on Mac",
                                        admittedAt: clock.now))
    }

    private func known(_ share: Share, in log: ShareLog) {
        XCTAssertEqual(log.match([share], isKnown: { _ in true }), [])
    }

    private func visits(_ log: ShareLog, _ share: Share) -> [ShareVisit] {
        (log.record(share.id)?.events ?? []).compactMap { event in
            if case .visit(let visit) = event.kind { return visit }
            return nil
        }
    }

    // MARK: - Visits

    func testConnectionsLessThanTwoMinutesApartAreOneVisitAndTheGapIsNotCounted() throws {
        let (log, share) = (log(), share())
        known(share, in: log)
        let start = clock.now
        log.connected(share.id, connection: 1, replacing: nil, from: "192.0.2.1")
        clock.move(600)
        log.disconnected(share.id, connection: 1)
        clock.move(119)
        log.tick()
        log.connected(share.id, connection: 2, replacing: nil, from: "192.0.2.1")
        clock.move(60)
        let watching = try XCTUnwrap(log.record(share.id))
        XCTAssertEqual(watching.visits.connectedSince, start, "since the visit began, not since the last reconnection")
        XCTAssertEqual(watching.visits.seconds(at: clock.now), 660)
        log.disconnected(share.id, connection: 2)
        XCTAssertEqual(log.record(share.id)?.visits.lastSeen, clock.now)
        clock.move(120)
        log.tick()
        XCTAssertEqual(visits(log, share), [ShareVisit(start: start, end: start + 779, seconds: 660, address: "192.0.2.1")])
        log.connected(share.id, connection: 3, replacing: nil, from: nil)
        XCTAssertEqual(log.record(share.id)?.visits.count, 2)
    }

    func testAPageThatTakesOverKeepsTheVisitAndIsNotedOncePerVisit() throws {
        let (log, share) = (log(), share())
        known(share, in: log)
        log.connected(share.id, connection: 1, replacing: nil, from: "192.0.2.1")
        clock.move(10)
        for connection in UInt64(2)...9 {
            log.connected(share.id, connection: connection, replacing: connection - 1, from: "192.0.2.7")
            clock.move(1)
        }
        // The hub says nothing of a connection it replaced; one that says so late changes nothing.
        log.disconnected(share.id, connection: 1)
        XCTAssertTrue(log.isConnected(share.id))
        let record = try XCTUnwrap(log.record(share.id))
        XCTAssertEqual(record.events.filter { $0.kind == .takenOver(sameAddress: false) }.count, 1)
        XCTAssertEqual(record.visits.count, 1)
        XCTAssertEqual(record.address, "192.0.2.7")
        log.disconnected(share.id, connection: 9)
        XCTAssertFalse(log.isConnected(share.id))
    }

    /// Each page joins on a queue of its own, so the second's joining may be reported first.
    func testTwoPagesThatJoinAtTheSameMomentLeaveNothingBehind() throws {
        let (log, share) = (log(), share())
        known(share, in: log)
        log.connected(share.id, connection: 2, replacing: 1, from: nil)
        log.connected(share.id, connection: 1, replacing: nil, from: nil)
        XCTAssertTrue(log.isConnected(share.id))
        log.disconnected(share.id, connection: 2)
        XCTAssertFalse(log.isConnected(share.id))
        XCTAssertTrue(log.waitUntilDisconnected([share.id], atMost: 0))
    }

    func testAClockSetBackTakesNoTimeAway() throws {
        let (log, share) = (log(), share())
        known(share, in: log)
        log.connected(share.id, connection: 1, replacing: nil, from: nil)
        clock.move(100)
        log.save()
        clock.move(-5_000)
        log.disconnected(share.id, connection: 1)
        XCTAssertEqual(log.record(share.id)?.visits.seconds(at: clock.now), 100)
    }

    // MARK: - Serve stops

    func testACrashLosesAtMostAMinuteAndTheVisitIsClosedAsAbout() throws {
        let (log, share) = (log(), share())
        known(share, in: log)
        let start = clock.now
        log.connected(share.id, connection: 1, replacing: nil, from: nil)
        log.tick()
        for _ in 0..<90 {
            clock.move(1)
            log.tick()
        }
        clock.move(3_600)
        XCTAssertEqual(self.log(isServe: false).record(share.id)?.visits.isConnected, true, "a command leaves it alone")
        let next = self.log()
        XCTAssertEqual(visits(next, share), [ShareVisit(start: start, end: start + 60, seconds: 60, isAbout: true)])
        XCTAssertEqual(next.record(share.id)?.visits.seconds(at: clock.now), 60)
    }

    func testACommandThatSavesAfterACrashAddsNoTime() throws {
        let (log, share) = (log(), share())
        known(share, in: log)
        log.connected(share.id, connection: 1, replacing: nil, from: nil)
        clock.move(60)
        log.save()
        clock.move(86_400)
        self.log(isServe: false).save()
        XCTAssertEqual(self.log().record(share.id)?.visits.seconds(at: clock.now), 60)
    }

    func testAShareThatIsGoneAtTheNextStartEndedAboutWhenTheLogWasLastSaved() throws {
        let (log, share, timed) = (log(), share(), share("Marcus", days: 0.5))
        known(share, in: log)
        known(timed, in: log)
        log.save()
        let saved = clock.now
        clock.move(86_400)
        let next = self.log()
        XCTAssertEqual(next.match([], isKnown: { _ in false }), [])
        XCTAssertEqual(next.record(share.id)?.ending, ShareEnding(at: saved, cause: .unknown, isAbout: true))
        XCTAssertEqual(next.record(timed.id)?.ending, ShareEnding(at: timed.endsAt, cause: .time))
    }

    func testAShareMadeWhileTheListWasReadIsNotTakenForAMissingOne() throws {
        let (log, share) = (log(), share())
        known(share, in: log)
        XCTAssertEqual(log.match([], isKnown: { $0 == share.id }), [])
        XCTAssertNil(log.record(share.id)?.ending)
    }

    // MARK: - The end

    func testAnEndedShareIsRecognisedByItsLinkAndBrowserAndCountsTheirUse() throws {
        let (log, share) = (log(), share(links: ["one", "two"]))
        known(share, in: log)
        XCTAssertNil(log.endedShare(forBrowser: "browser-Robin"), "a live share is the registry's to answer for")
        log.end(share, ShareEnding(at: clock.now, cause: .mac))
        log.end(share, ShareEnding(at: clock.now + 9, cause: .page))
        XCTAssertEqual(log.endedShare(forBrowser: "browser-Robin")?.ending?.cause, .mac, "the first end is the one")
        XCTAssertEqual(log.endedShare(forLink: "one")?.id, share.id)
        XCTAssertNil(log.endedShare(forLink: "three"))
        clock.move(5)
        log.countRefused(share.id)
        XCTAssertEqual(log.record(share.id)?.refusedCount, 1)
        XCTAssertEqual(log.record(share.id)?.lastRefusedAt, clock.now)
    }

    func testAfterFourteenDaysNameAddressAndHashesLeaveTheFileTogether() throws {
        let (log, share, other) = (log(), share("Robin Ashdown"), share("Priya"))
        known(share, in: log)
        known(other, in: log)
        log.connected(share.id, connection: 1, replacing: nil, from: "192.0.2.99")
        log.disconnected(share.id, connection: 1)
        log.end(share, ShareEnding(at: clock.now, cause: .mac))
        log.save()
        let before = try String(contentsOfFile: file, encoding: .utf8)
        XCTAssertTrue(before.contains("Robin Ashdown") && before.contains("192.0.2.99"))
        clock.move(14 * 86_400)
        log.tick()
        XCTAssertNotNil(log.record(share.id))
        clock.move(1)
        log.tick()
        XCTAssertNil(log.record(share.id))
        let after = try String(contentsOfFile: file, encoding: .utf8)
        for gone in ["Robin Ashdown", "192.0.2.99", "browser-Robin Ashdown", share.id.description] {
            XCTAssertFalse(after.contains(gone), gone)
        }
        XCTAssertEqual(self.log().record(other.id)?.events, [], "a live share keeps its figures, not its old lines")
    }

    // MARK: - The file

    func testALogThatCannotBeWrittenIsKeptAndWrittenLater() throws {
        let (log, share) = (log(), share())
        known(share, in: log)
        log.save()
        try directory.setWrites(of: SharingStateFile.logFileName, possible: false)
        log.end(share, ShareEnding(at: clock.now, cause: .mac))
        log.tick()
        XCTAssertNil(self.log(isServe: false).record(share.id)?.ending)
        try directory.setWrites(of: SharingStateFile.logFileName, possible: true)
        log.tick()
        XCTAssertEqual(self.log(isServe: false).record(share.id)?.ending?.cause, .mac)
    }

    func testWhatACommandWroteIsTakenAndNotOverwritten() throws {
        let (serve, share) = (log(), share())
        known(share, in: serve)
        serve.save()
        let command = log(isServe: false)
        command.end(share, ShareEnding(at: clock.now, cause: .mac))
        command.save()
        serve.save()
        XCTAssertEqual(serve.record(share.id)?.ending?.cause, .mac)
        XCTAssertEqual(serve.endedShare(forBrowser: "browser-Robin")?.id, share.id)
        XCTAssertEqual(log().record(share.id)?.ending?.cause, .mac)
    }

    func testABrokenLogStartsAgainAndStopsNothing() throws {
        let share = share()
        known(share, in: log())
        try FileManager.default.createDirectory(atPath: directory.path, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try PrivateFile.replace(path: file, data: Data("not a log".utf8))
        let log = log()
        XCTAssertEqual(log.all(), [])
        known(share, in: log)
        log.save()
        XCTAssertEqual(self.log().all().map(\.id), [share.id])
    }

    func testTheFileIsPrivateAndAShareKeepsALimitedNumberOfLines() throws {
        let (log, share) = (log(), share())
        known(share, in: log)
        for _ in 0..<(TimingConstants.sharingEventsPerShare + 20) { log.add(.wrongCode, to: share) }
        log.save()
        XCTAssertEqual(log.record(share.id)?.events.count, TimingConstants.sharingEventsPerShare)
        XCTAssertEqual(log.record(share.id)?.refusedCount, TimingConstants.sharingEventsPerShare + 20)
        let mode = try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
    }

    func testAServeWithoutGuestsGoesOnForgetting() throws {
        let timer = ShareLog.forgetOldRegularly(in: directory.path, every: 1)
        defer { timer.cancel() }
        // Written after the first time it looked, by a share that ended 15 days ago.
        Thread.sleep(forTimeInterval: 0.3)
        let old = Date(timeIntervalSinceNow: -15 * 86_400)
        let log = ShareLog(directory: directory.path, isServe: false, retentionDays: 14, now: { old })
        log.end(share("Robin"), ShareEnding(at: old, cause: .time))
        log.save()
        XCTAssertTrue(try String(contentsOfFile: file, encoding: .utf8).contains("Robin"))
        XCTAssertTrue(waitUntil(timeout: 10) { (try? String(contentsOfFile: self.file, encoding: .utf8).contains("Robin")) == false })
    }
}
