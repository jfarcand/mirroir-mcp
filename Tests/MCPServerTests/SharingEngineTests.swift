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
// ABOUTME: Tests ending shares from every side: the owner, the clock, another process, a broken file, a failed save.
// ABOUTME: Real files and the real registry and log; the connections are stand-ins that leave when they are cut.

import HelperLib
import XCTest
@testable import mirroir_mcp

final class SharingEngineTests: XCTestCase {

    private let clock = SharingClock()
    private let directory = SharingDirectory()
    private let connections = StandInConnections()
    private static let day = 86_400

    override func tearDownWithError() throws { try directory.remove() }

    private func engine(isServe: Bool = true, cutWait: TimeInterval = 0.05) throws -> SharingEngine {
        let clock = clock
        let registry = ShareRegistry(directory: directory.path, reloadInterval: 0, now: { clock.now },
                                         uptime: { clock.now.timeIntervalSince1970 })
        let log = ShareLog(directory: directory.path, isServe: isServe, retentionDays: 14, now: { clock.now })
        let engine = SharingEngine(registry: registry, log: log, now: { clock.now }, cutWait: cutWait)
        if isServe { engine.watch(connections) }
        return engine
    }

    /// Share with `name`, let a browser in, and connect it.
    private func watching(_ name: String, in engine: SharingEngine, days: Int = 1) throws -> GuestIdentity {
        let (share, token) = try engine.share(with: name, lasting: days * Self.day)
        let guest = try admit("browser-" + name, to: share, token, in: engine)
        XCTAssertTrue(connections.connect(engine.watcher(for: guest, from: "192.0.2.1", page: nil)))
        return guest
    }

    private func admit(_ browser: String, to share: Share, _ token: String,
                       in engine: SharingEngine) throws -> GuestIdentity {
        let admitted = try engine.admit(browserHash: browser, label: "Safari on Mac", link: OAuthSecret.hash(token),
                                        to: share.id)
        return GuestIdentity(share: share.id, admission: try XCTUnwrap(admitted.admission).id)
    }

    private func mayWatch(_ guest: GuestIdentity, in engine: SharingEngine) -> Bool {
        engine.watcher(for: guest, from: nil, page: nil).mayWatch()
    }

    // MARK: - End

    func testEndCutsThatGuestOnlyAndSaysWhatItDid() throws {
        let engine = try engine()
        let (robin, priya) = (try watching("Robin", in: engine), try watching("Priya", in: engine))
        clock.move(60)
        let result = try XCTUnwrap(engine.end(robin.share, from: .page))
        XCTAssertEqual(result.outcome, .ended)
        XCTAssertEqual(result.shares.map(\.name), ["Robin"])
        XCTAssertEqual(result.shares.first?.ending, ShareEnding(at: clock.now, cause: .page))
        XCTAssertEqual(result.shares.first?.figures.seconds, 60)
        XCTAssertEqual(result.wereWatching, [robin.share])
        XCTAssertFalse(result.isStillClosing)
        XCTAssertFalse(connections.isConnected(robin.share))
        XCTAssertFalse(mayWatch(robin, in: engine))
        XCTAssertTrue(connections.isConnected(priya.share))
        XCTAssertTrue(mayWatch(priya, in: engine))
        XCTAssertEqual(try self.engine(isServe: false).list().shares.map(\.name), ["Priya"], "on disk too")
    }

    func testEndingTwiceKeepsTheFirstEndAndAnUnknownShareIsNone() throws {
        let engine = try engine()
        let robin = try watching("Robin", in: engine)
        let first = clock.now
        _ = engine.end(robin.share, from: .mac)
        clock.move(50)
        let again = try XCTUnwrap(engine.end(robin.share, from: .page))
        XCTAssertEqual(again.outcome, .alreadyEnded)
        XCTAssertEqual(again.shares.first?.ending, ShareEnding(at: first, cause: .mac))
        XCTAssertNil(engine.end(ShareID(), from: .mac))
    }

    func testAConnectionThatDoesNotCloseIsReported() throws {
        let engine = try engine()
        let robin = try watching("Robin", in: engine)
        connections.ignoresCuts = true
        XCTAssertEqual(engine.end(robin.share, from: .mac)?.isStillClosing, true)
    }

    func testStopAllEndsEveryoneAndTheOwnerCanShareAgain() throws {
        let engine = try engine()
        let guests = try ["Robin", "Priya", "Marcus"].map { try watching($0, in: engine) }
        let result = engine.endAll(from: .mac)
        XCTAssertEqual(result.outcome, .ended)
        XCTAssertEqual(Set(result.shares.map(\.name)), ["Robin", "Priya", "Marcus"])
        XCTAssertEqual(result.wereWatching, Set(guests.map(\.share)))
        for guest in guests { XCTAssertFalse(connections.isConnected(guest.share)) }
        XCTAssertEqual(engine.list().shares, [])
        XCTAssertTrue(mayWatch(try watching("Robin", in: engine), in: engine))
    }

    func testABrowserThatIsReplacedIsCutEvenIfTheOtherNeverConnects() throws {
        let engine = try engine()
        let first = try watching("Robin", in: engine)
        let (share, token) = try engine.newLink(for: first.share)
        XCTAssertTrue(connections.isConnected(first.share), "a new link alone cuts nobody")
        let second = try admit("another", to: share, token, in: engine)
        XCTAssertFalse(connections.isConnected(first.share))
        XCTAssertFalse(connections.connect(engine.watcher(for: first, from: nil, page: nil)), "arriving late, it takes no place")
        XCTAssertTrue(mayWatch(second, in: engine))
    }

    // MARK: - An end that cannot be saved

    func testAnEndThatCannotBeSavedEndsEveryoneAndTheHistoryStays() throws {
        let engine = try engine()
        let (robin, priya) = (try watching("Robin", in: engine), try watching("Priya", in: engine))
        try directory.setWrites(of: SharingStateFile.sharesFileName, possible: false)
        let result = try XCTUnwrap(engine.end(robin.share, from: .mac))
        XCTAssertEqual(result.outcome, .everyoneEnded)
        XCTAssertEqual(result.shares.map(\.name), ["Robin"])
        XCTAssertEqual(result.others.map(\.name), ["Priya"])
        XCTAssertEqual(result.others.first?.ending.cause, .listRemoved)
        XCTAssertEqual(result.wereWatching, [robin.share, priya.share])
        XCTAssertFalse(connections.isConnected(priya.share))
        XCTAssertEqual(Set(try self.engine(isServe: false).list().ended.map(\.name)), ["Robin", "Priya"])
    }

    func testAnEndOnNoDiskStaysOnTopUntilEndAgainSavesIt() throws {
        let engine = try engine()
        let (robin, priya) = (try watching("Robin", in: engine), try watching("Priya", in: engine))
        try directory.setWritable(false)
        let ended = clock.now
        XCTAssertEqual(engine.end(robin.share, from: .mac)?.outcome, .notSaved)
        XCTAssertTrue(connections.isConnected(priya.share), "the others go on")
        clock.move(30)
        engine.tick()
        XCTAssertEqual(engine.list().shares.first?.state, .endNotSaved(at: ended))
        XCTAssertEqual(engine.list().ended, [], "it is shown once")
        XCTAssertEqual(engine.end(robin.share, from: .mac)?.outcome, .notSaved)
        try directory.setWritable(true)
        let again = try XCTUnwrap(engine.end(robin.share, from: .page))
        XCTAssertEqual(again.outcome, .ended)
        XCTAssertEqual(again.shares.first?.ending, ShareEnding(at: ended, cause: .mac), "the time of the first End")
        XCTAssertEqual(engine.list().shares.map(\.name), ["Priya"])
        XCTAssertEqual(engine.list().ended.map(\.name), ["Robin"])
    }

    func testAnEndSavedOnlyInTheLogHoldsAfterARestart() throws {
        let robin = try watching("Robin", in: engine())
        let shares = try Data(contentsOf: URL(fileURLWithPath: directory.file(SharingStateFile.sharesFileName)))
        _ = try engine().end(robin.share, from: .mac)
        // The list as it was before the End, as a failed save leaves it.
        try PrivateFile.replace(path: directory.file(SharingStateFile.sharesFileName), data: shares)
        let restarted = try engine()
        XCTAssertFalse(mayWatch(robin, in: restarted))
        XCTAssertEqual(restarted.list().shares, [])
        XCTAssertEqual(try self.engine(isServe: false).registry.all(), [], "and the list is corrected")
    }

    // MARK: - The clock

    func testAShareReachesItsEndIsCutAndStaysOverWhenTheClockIsSetBack() throws {
        let engine = try engine()
        let robin = try watching("Robin", in: engine)
        let end = try XCTUnwrap(engine.registry.share(robin.share)).endsAt
        clock.move(TimeInterval(Self.day) + 5)
        engine.tick()
        XCTAssertFalse(connections.isConnected(robin.share))
        XCTAssertEqual(engine.list().ended.first?.ending, ShareEnding(at: end, cause: .time))
        clock.move(-3_600)
        engine.tick()
        XCTAssertFalse(mayWatch(robin, in: engine))
        XCTAssertFalse(mayWatch(robin, in: try self.engine()), "also across a restart")
    }

    /// The page asks why at once, and its message stays: it must never be told that this browser is unknown.
    func testAPageThatIsCutIsToldThatTheShareEndedHoweverItEnded() throws {
        let engine = try engine()
        func admitted(_ name: String) throws -> (share: ShareID, cookie: String) {
            let (share, token) = try engine.share(with: name, lasting: Self.day)
            let cookie = HostCookie.freshValue()
            let guest = try admit(OAuthSecret.hash(cookie), to: share, token, in: engine)
            XCTAssertTrue(connections.connect(engine.watcher(for: guest, from: nil, page: nil)))
            return (share.id, cookie)
        }
        func assertToldAtTheCut(_ name: String, _ end: (ShareID) throws -> Void) throws {
            let (share, cookie) = try admitted(name)
            var told: [ShareID?] = []
            connections.onCut = {
                if case .ended(let id) = engine.visitor(presenting: cookie) { told.append(id) } else { told.append(nil) }
            }
            try end(share)
            XCTAssertEqual(told, [share], name)
        }
        try assertToldAtTheCut("owner") { _ = engine.end($0, from: .page) }
        try assertToldAtTheCut("command") {
            XCTAssertEqual(try self.engine(isServe: false).end($0, from: .mac)?.outcome, .ended)
            clock.move(1)
            engine.tick()
        }
        try assertToldAtTheCut("time") { _ in
            clock.move(TimeInterval(Self.day) + 1)
            engine.tick()
        }
        connections.onCut = nil
        let (share, cookie) = try admitted("before the tick")
        clock.move(TimeInterval(Self.day) + 1)
        guard case .ended(share) = engine.visitor(presenting: cookie) else { return XCTFail("ended") }
    }

    func testAShareWhoseTimeCameWhileNothingRanEndedAtThatTime() throws {
        let robin = try watching("Robin", in: engine())
        let end = try XCTUnwrap(engine().registry.share(robin.share)).endsAt
        clock.move(TimeInterval(3 * Self.day))
        XCTAssertEqual(try engine().list().ended.first?.ending, ShareEnding(at: end, cause: .time))
    }

    // MARK: - Another process

    func testAnEndWrittenByACommandCutsTheGuestAtTheNextTickAndKeepsItsReason() throws {
        let engine = try engine()
        let (robin, priya) = (try watching("Robin", in: engine), try watching("Priya", in: engine))
        XCTAssertEqual(try self.engine(isServe: false).end(robin.share, from: .mac)?.outcome, .ended)
        clock.move(1)
        engine.tick()
        XCTAssertFalse(connections.isConnected(robin.share))
        XCTAssertTrue(connections.isConnected(priya.share))
        XCTAssertEqual(engine.list().ended.map(\.ending.cause), [.mac])
        XCTAssertEqual(engine.log.endedShare(forBrowser: "browser-Robin")?.id, robin.share)
    }

    func testAListThatCannotBeReadCutsEveryoneAndEndsNobody() throws {
        let engine = try engine()
        let guests = [try watching("Robin", in: engine), try watching("Priya", in: engine)]
        let path = directory.file(SharingStateFile.sharesFileName)
        let good = try Data(contentsOf: URL(fileURLWithPath: path))
        try PrivateFile.replace(path: path, data: Data("{".utf8))
        clock.move(1)
        engine.tick()
        for guest in guests {
            XCTAssertFalse(connections.isConnected(guest.share))
            XCTAssertFalse(mayWatch(guest, in: engine))
        }
        XCTAssertTrue(engine.list().isUnreadable)
        XCTAssertEqual(engine.list().ended, [])
        try PrivateFile.replace(path: path, data: good)
        clock.move(1)
        engine.tick()
        XCTAssertFalse(engine.list().isUnreadable)
        XCTAssertEqual(engine.list().shares.count, 2)
        for guest in guests { XCTAssertFalse(connections.isConnected(guest.share), "no picture without a new check") }
    }

    // MARK: - What the owner sees

    func testTheListShowsWhoIsWatchingFirstThenWhoWasSeenLast() throws {
        let engine = try engine()
        _ = try engine.share(with: "Nobody yet", lasting: Self.day)
        let early = try watching("Alex", in: engine)
        connections.leave(early.share)
        clock.move(300)
        let late = try watching("Marcus", in: engine)
        connections.leave(late.share)
        clock.move(300)
        _ = try watching("Robin", in: engine)
        let list = engine.list()
        XCTAssertEqual(list.shares.map(\.name), ["Robin", "Marcus", "Alex", "Nobody yet"])
        XCTAssertEqual(list.shares.first?.state, .watching(since: clock.now))
        XCTAssertEqual(list.shares.last?.state, .notWatching(lastSeen: nil))
        let sent = try JSONDecoder().decode(SharingList.self, from: JSONEncoder().encode(list))
        XCTAssertEqual(sent, list)
    }

    func testAShareHasOneBudgetWhateverConnects() throws {
        let engine = try engine()
        let (robin, priya) = (try watching("Robin", in: engine), try watching("Priya", in: engine))
        XCTAssertTrue(engine.watcher(for: robin, from: nil, page: nil).budget === engine.watcher(for: robin, from: nil, page: nil).budget)
        XCTAssertFalse(engine.watcher(for: robin, from: nil, page: nil).budget === engine.watcher(for: priya, from: nil, page: nil).budget)
    }

    func testNoFileHoldsALinkOrAnAddressOutsideTheLog() throws {
        let engine = try engine()
        let (_, token) = try engine.share(with: "Robin", lasting: Self.day)
        _ = try watching("Priya", in: engine)
        engine.log.save()
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) {
            let text = try String(contentsOfFile: directory.file(name), encoding: .utf8)
            XCTAssertFalse(text.contains(token), name)
            if name != SharingStateFile.logFileName { XCTAssertFalse(text.contains("192.0.2.1"), name) }
        }
    }

    // MARK: - Ends while the files fail

    private func makeUnreadable(_ engine: SharingEngine) throws {
        try PrivateFile.replace(path: directory.file(SharingStateFile.sharesFileName), data: Data("{".utf8))
        clock.move(1)
        engine.tick()
        XCTAssertTrue(engine.list().isUnreadable)
    }

    func testAnEndWhileTheListCannotBeReadSaysThatEveryoneEnded() throws {
        let engine = try engine()
        let (robin, priya) = (try watching("Robin", in: engine), try watching("Priya", in: engine))
        try makeUnreadable(engine)
        XCTAssertNil(engine.end(ShareID(), from: .page), "no such share, so nothing is removed")
        XCTAssertTrue(engine.list().isUnreadable)
        let result = try XCTUnwrap(engine.end(robin.share, from: .page))
        XCTAssertEqual(result.outcome, .everyoneEnded)
        XCTAssertTrue(result.wasUnreadable)
        XCTAssertEqual(result.shares.map(\.id), [robin.share])
        XCTAssertEqual(result.others.map(\.id), [priya.share])
        clock.move(1)
        engine.tick()
        XCTAssertFalse(engine.list().isUnreadable)
        XCTAssertEqual(engine.log.record(robin.share)?.ending?.cause, .page)
        XCTAssertEqual(engine.log.record(priya.share)?.ending?.cause, .listRemoved)
    }

    func testStopAllWhileTheListCannotBeReadEndsEachFromWhereItWasAsked() throws {
        let engine = try engine()
        let guests = [try watching("Robin", in: engine), try watching("Priya", in: engine)]
        try makeUnreadable(engine)
        try directory.setWritable(false)
        let failed = engine.endAll(from: .page)
        try directory.setWritable(true)
        XCTAssertEqual(failed.outcome, .notSaved)
        XCTAssertEqual(Set(failed.shares.map(\.id)), Set(guests.map(\.share)))
        XCTAssertEqual(engine.list().shares.count, 2, "each could come back, and can be ended again")
        let result = engine.endAll(from: .page)
        XCTAssertEqual(result.outcome, .everyoneEnded)
        XCTAssertTrue(engine.list().shares.isEmpty)
        for guest in guests { XCTAssertEqual(engine.log.record(guest.share)?.ending?.cause, .page) }
    }

    func testAnEndOfAShareThatReachedItsTimeCostsNobodyTheirs() throws {
        let engine = try engine()
        let robin = try watching("Robin", in: engine)
        let priya = try watching("Priya", in: engine, days: 3)
        try directory.setWrites(of: SharingStateFile.sharesFileName, possible: false)
        clock.move(TimeInterval(Self.day + 1))
        engine.tick()
        XCTAssertEqual(engine.end(robin.share, from: .page)?.outcome, .alreadyEnded)
        XCTAssertTrue(mayWatch(priya, in: engine))
        XCTAssertTrue(connections.isConnected(priya.share))
    }

    func testWhoWasLetInIsKnownAfterItsLineIsForgotten() throws {
        let engine = try engine()
        let robin = try watching("Robin", in: engine, days: 30)
        let admittedAt = clock.now
        clock.move(TimeInterval(15 * Self.day))
        engine.tick()
        let record = try XCTUnwrap(engine.log.record(robin.share))
        XCTAssertFalse(record.events.contains { if case .admitted = $0.kind { true } else { false } })
        XCTAssertEqual(record.browser, "Safari on Mac")
        XCTAssertEqual(record.admittedAt, admittedAt)
    }

    func testAGuestWhoseShareEndedWhileServeWasOffIsStillToldSo() throws {
        let guest = try watching("Robin", in: try engine())
        clock.move(TimeInterval(Self.day + 1))
        // What the app and the commands do while serve is off: read the list, and nothing more.
        XCTAssertEqual(try engine(isServe: false).list().shares, [])
        let back = try engine()
        XCTAssertEqual(back.log.endedShare(forBrowser: "browser-Robin")?.id, guest.share)
        XCTAssertEqual(back.log.record(guest.share)?.ending?.cause, .time)
    }

    // MARK: - A list that cannot be read

    func testARepairedOrRemovedListIsTakenUpAndTold() throws {
        let engine = try engine()
        let robin = try watching("Robin", in: engine)
        let path = directory.file(SharingStateFile.sharesFileName)
        let good = try Data(contentsOf: URL(fileURLWithPath: path))
        let told = Collected<Bool>()
        engine.onChange { told.add(true) }
        func tick() -> Int {
            told.removeAll()
            clock.move(1)
            engine.tick()
            return told.values.count
        }
        try PrivateFile.replace(path: path, data: Data("{".utf8))
        XCTAssertGreaterThan(tick(), 0)
        XCTAssertFalse(mayWatch(robin, in: engine))
        try PrivateFile.replace(path: path, data: good)
        XCTAssertGreaterThan(tick(), 0, "the screens said that nobody can watch")
        XCTAssertTrue(mayWatch(robin, in: engine))
        try PrivateFile.replace(path: path, data: Data("{".utf8))
        _ = tick()
        try FileManager.default.removeItem(atPath: path)
        XCTAssertGreaterThan(tick(), 0)
        XCTAssertFalse(engine.list().isUnreadable, "moved aside, as the error says to")
        XCTAssertEqual(tick(), 0, "nothing more to tell")
    }

    func testAServeWithoutGuestsEndsAndForgetsWhatReachedItsTime() throws {
        let timer = SharingEngine.forgetOldRegularly(in: directory.path, every: 1)
        defer { timer.cancel() }
        // Written after the first time it looked: a share of 2 hours, made 40 days ago, that nothing ended.
        Thread.sleep(forTimeInterval: 0.3)
        let old = Date(timeIntervalSinceNow: -40 * 86_400)
        let past = SharingEngine(registry: ShareRegistry(directory: directory.path, now: { old }),
                                 log: ShareLog(directory: directory.path, isServe: true, now: { old }), now: { old })
        _ = try past.share(with: "Robin", lasting: 7_200)
        past.tick()
        let files = [SharingStateFile.sharesFileName, SharingStateFile.logFileName].map(directory.file)
        let holdName = { files.filter { (try? String(contentsOfFile: $0, encoding: .utf8).contains("Robin")) ?? true } }
        XCTAssertEqual(holdName(), files)
        XCTAssertTrue(waitUntil(timeout: 10) { holdName().isEmpty })
    }
}
