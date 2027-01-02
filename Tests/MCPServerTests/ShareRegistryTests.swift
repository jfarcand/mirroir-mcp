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
// ABOUTME: Tests the live shares: who may watch, links, a replaced browser, ends that cannot be saved, and the other process.
// ABOUTME: Each test has its own directory and its own clock; the file failures are real ones, made with file modes.

import HelperLib
import XCTest
@testable import mirroir_mcp

final class ShareRegistryTests: XCTestCase {

    /// A clock the test moves. Its lock makes it safe to read from any thread.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_800_000_000)
        var now: Date { lock.withLock { date } }
        func move(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
    }

    private var directory = ""
    private let clock = Clock()
    private var file: String { directory + "/" + SharingStateFile.sharesFileName }

    override func setUpWithError() throws {
        directory = NSTemporaryDirectory() + "mirroir-shares-" + UUID().uuidString
    }

    override func tearDownWithError() throws {
        guard FileManager.default.fileExists(atPath: directory) else { return }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)
        try FileManager.default.removeItem(atPath: directory)
    }

    private func registry(reloadInterval: TimeInterval = 0) throws -> ShareRegistry {
        let clock = clock
        return ShareRegistry(directory: directory, reloadInterval: reloadInterval, now: { clock.now },
                                 uptime: { clock.now.timeIntervalSince1970 })
    }

    /// Make every write of the shares fail while the file can still be read and
    /// removed: the temporary file's place is taken by a directory that is not empty.
    private func setWrites(possible: Bool) throws {
        let blocker = "\(file).\(getpid()).tmp"
        if possible {
            try FileManager.default.removeItem(atPath: blocker)
        } else {
            try FileManager.default.createDirectory(atPath: blocker + "/x", withIntermediateDirectories: true)
        }
    }

    private func setDirectory(writable: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: writable ? 0o700 : 0o500], ofItemAtPath: directory)
    }

    /// Share with `name` and let a browser in.
    private func admitted(_ name: String, in registry: ShareRegistry,
                          browser: String = "browser") throws -> (share: Share, guest: GuestIdentity) {
        let made = try registry.add(name: name, lasting: 3_600)
        let share = try registry.admit(browserHash: browser, label: "Safari on Mac",
                                       link: OAuthSecret.hash(made.token), to: made.share.id)
        return (share, GuestIdentity(share: share.id, admission: try XCTUnwrap(share.admission).id))
    }

    // MARK: - Letting in

    func testAGuestWatchesOnlyOnceLetInAndOnlyUntilTheEnd() throws {
        let registry = try registry()
        let (share, guest) = try admitted("Robin", in: registry)
        XCTAssertEqual(registry.end(for: guest), share.endsAt)
        clock.move(3_600)
        XCTAssertNil(registry.end(for: guest))
        XCTAssertNil(registry.share(share.id))
    }

    func testALinkLetsOneBrowserInOnce() throws {
        let registry = try registry()
        let made = try registry.add(name: "Robin", lasting: 3_600)
        let hash = OAuthSecret.hash(made.token)
        _ = try registry.admit(browserHash: "one", label: "", link: hash, to: made.share.id)
        XCTAssertThrowsError(try registry.admit(browserHash: "two", label: "", link: hash, to: made.share.id)) {
            XCTAssertEqual($0 as? ShareRules.Refusal, .linkNotUsable)
        }
        XCTAssertEqual(registry.share(forBrowser: "one")?.id, made.share.id)
        XCTAssertNil(registry.share(forBrowser: "two"))
        XCTAssertEqual(registry.share(forLink: hash)?.id, made.share.id, "a spent link is still known")
    }

    func testALinkOfOneShareDoesNotOpenAnother() throws {
        let registry = try registry()
        let robin = try registry.add(name: "Robin", lasting: 3_600)
        let priya = try registry.add(name: "Priya", lasting: 3_600)
        XCTAssertThrowsError(try registry.admit(browserHash: "b", label: "", link: OAuthSecret.hash(robin.token),
                                                to: priya.share.id))
        XCTAssertNil(registry.share(priya.share.id)?.admission)
    }

    func testANewBrowserReplacesTheOneBefore() throws {
        let registry = try registry()
        let (share, first) = try admitted("Robin", in: registry, browser: "one")
        let link = try registry.newLink(for: share.id)
        XCTAssertNotNil(registry.end(for: first), "a new link alone cuts nobody")
        let second = try registry.admit(browserHash: "two", label: "", link: OAuthSecret.hash(link.token), to: share.id)
        XCTAssertNil(registry.end(for: first))
        XCTAssertNil(registry.share(forBrowser: "one"))
        XCTAssertNotNil(registry.end(for: GuestIdentity(share: share.id,
                                                       admission: try XCTUnwrap(second.admission).id)))
    }

    func testANewLinkStopsTheOldOneAndTheListStaysShort() throws {
        let registry = try registry()
        let made = try registry.add(name: "Robin", lasting: 3_600)
        for _ in 0..<TimingConstants.sharingLinksPerShare { _ = try registry.newLink(for: made.share.id) }
        let links = try XCTUnwrap(registry.share(made.share.id)).links
        XCTAssertEqual(links.count, TimingConstants.sharingLinksPerShare)
        XCTAssertEqual(links.filter { $0.state == .unused }.count, 1)
        XCTAssertNil(registry.share(forLink: OAuthSecret.hash(made.token)))
    }

    func testTwoPeopleCannotHaveTheSameNameUntilOneShareEnds() throws {
        let registry = try registry()
        let made = try registry.add(name: "Robin", lasting: 3_600)
        XCTAssertThrowsError(try registry.add(name: "robin", lasting: 60)) {
            XCTAssertEqual($0 as? ShareRules.Refusal, .nameInUse("Robin"))
        }
        XCTAssertEqual(registry.markEnded([made.share.id]).count, 1)
        XCTAssertNoThrow(try registry.add(name: "robin", lasting: 60))
    }

    func testMoreTimeCountsFromNowAndNeverShortens() throws {
        let registry = try registry()
        let (share, guest) = try admitted("Robin", in: registry)
        XCTAssertThrowsError(try registry.extend(share.id, lasting: 60)) {
            XCTAssertEqual($0 as? ShareRules.Refusal, .notLater)
        }
        clock.move(3_000)
        XCTAssertEqual(try registry.extend(share.id, lasting: 3_600).endsAt, clock.now + 3_600)
        clock.move(3_000)
        XCTAssertNotNil(registry.end(for: guest), "the browser let in needs no new link")
    }

    // MARK: - Ending

    func testAnEndCountsBeforeItIsSavedAndLeavesOthersAlone() throws {
        let registry = try registry()
        let (robin, robinGuest) = try admitted("Robin", in: registry, browser: "r")
        let (_, priyaGuest) = try admitted("Priya", in: registry, browser: "p")
        XCTAssertEqual(registry.markEnded([robin.id]).map(\.name), ["Robin"])
        XCTAssertNil(registry.end(for: robinGuest))
        XCTAssertNotNil(registry.end(for: priyaGuest))
        XCTAssertEqual(registry.markEnded([robin.id]), [], "a second End finds nothing")
        XCTAssertEqual(registry.saveEnds(orRemoveFile: true), .saved)
        XCTAssertTrue(registry.endsNotSaved().isEmpty)
        let restarted = try self.registry()
        XCTAssertNil(restarted.end(for: robinGuest))
        XCTAssertNotNil(restarted.end(for: priyaGuest))
    }

    func testAnEndIsNotUndoneByAnotherChangeOrAReload() throws {
        let registry = try registry()
        let (robin, guest) = try admitted("Robin", in: registry)
        _ = registry.markEnded([robin.id])
        XCTAssertThrowsError(try registry.extend(robin.id, lasting: 7_200))
        XCTAssertThrowsError(try registry.newLink(for: robin.id))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 5)], ofItemAtPath: file)
        _ = registry.noticeExternalChanges()
        XCTAssertNil(registry.end(for: guest))
        _ = try registry.add(name: "Priya", lasting: 60)
        XCTAssertTrue(registry.endsNotSaved().isEmpty, "the next save writes the end too")
        XCTAssertNil(try self.registry().end(for: guest))
    }

    func testWhenNothingCanBeWrittenTheEndHoldsAndCanBeTriedAgain() throws {
        let registry = try registry()
        let (robin, guest) = try admitted("Robin", in: registry)
        try setDirectory(writable: false)
        _ = registry.markEnded([robin.id])
        let endedAt = clock.now
        XCTAssertEqual(registry.saveEnds(orRemoveFile: true), .notSaved)
        XCTAssertNil(registry.end(for: guest))
        XCTAssertEqual(registry.endsNotSaved(), [robin.id: endedAt])
        clock.move(60)
        try setDirectory(writable: true)
        XCTAssertEqual(registry.saveEnds(orRemoveFile: true), .saved)
        XCTAssertNil(try self.registry().end(for: guest))
    }

    func testWhenTheFileCannotBeReadAnEndRemovesItAndEndsEveryone() throws {
        let registry = try registry()
        let (robin, _) = try admitted("Robin", in: registry, browser: "r")
        let (_, priyaGuest) = try admitted("Priya", in: registry, browser: "p")
        try PrivateFile.replace(path: file, data: Data("not json".utf8))
        _ = registry.markEnded([robin.id])
        guard case .everyoneEnded(let others) = registry.saveEnds(orRemoveFile: true) else { return XCTFail("the file must go") }
        XCTAssertEqual(others.map(\.name), ["Priya"])
        XCTAssertNil(registry.end(for: priyaGuest))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file))
        XCTAssertTrue(try self.registry().all().isEmpty)
    }

    func testAnExpiredShareStaysEndedWhenTheClockIsSetBack() throws {
        let registry = try registry()
        let (_, guest) = try admitted("Robin", in: registry)
        clock.move(3_600)
        XCTAssertEqual(registry.markExpired().map(\.name), ["Robin"])
        XCTAssertEqual(registry.saveEnds(orRemoveFile: true), .saved)
        clock.move(-3_600)
        XCTAssertNil(registry.end(for: guest))
        XCTAssertNil(try self.registry().end(for: guest))
    }

    func testStopAllEndsEveryShare() throws {
        let registry = try registry()
        let (_, robin) = try admitted("Robin", in: registry, browser: "r")
        let waiting = try registry.add(name: "Priya", lasting: 3_600)
        XCTAssertEqual(registry.markAllEnded().count, 2)
        XCTAssertNil(registry.end(for: robin))
        XCTAssertThrowsError(try registry.admit(browserHash: "p", label: "", link: OAuthSecret.hash(waiting.token),
                                                to: waiting.share.id), "a code typed at that moment lets nobody in")
    }

    func testStopAllSurvivesASaveAReloadAndARestart() throws {
        let registry = try registry()
        let (_, robin) = try admitted("Robin", in: registry)
        _ = registry.markAllEnded()
        XCTAssertEqual(registry.saveEnds(orRemoveFile: true), .saved)
        XCTAssertEqual(registry.noticeExternalChanges(), [])
        XCTAssertNil(registry.end(for: robin))
        XCTAssertTrue(try self.registry().all().isEmpty)
        XCTAssertNoThrow(try registry.add(name: "Robin", lasting: 60), "sharing again at the Mac works")
        XCTAssertEqual(registry.all().count, 1)
    }

    func testStopAllEndsAShareMadeByAnotherProcessThatWasNotSeenYet() throws {
        let serve = try registry(reloadInterval: 60)
        let (_, priya) = try admitted("Priya", in: try registry())
        XCTAssertNil(serve.end(for: priya), "not read yet")
        _ = serve.markAllEnded()
        XCTAssertEqual(serve.saveEnds(orRemoveFile: true), .saved)
        XCTAssertNil(serve.end(for: priya))
        XCTAssertNil(try registry().end(for: priya))
        XCTAssertEqual(serve.noticeExternalChanges().map(\.name), ["Priya"], "so its end is logged")
    }

    func testAnEndPressedWhileTheFileIsBrokenHoldsOnceItIsRepaired() throws {
        for stopAll in [false, true] {
            let registry = try registry()
            let (robin, guest) = try admitted("Robin", in: registry, browser: "\(stopAll)")
            let good = try Data(contentsOf: URL(fileURLWithPath: file))
            try PrivateFile.replace(path: file, data: Data("not json".utf8))
            _ = registry.noticeExternalChanges()
            _ = stopAll ? registry.markAllEnded() : registry.markEnded([robin.id])
            try PrivateFile.replace(path: file, data: good)
            _ = registry.noticeExternalChanges()
            XCTAssertNil(registry.end(for: guest))
            XCTAssertEqual(registry.saveEnds(orRemoveFile: true), .saved)
            XCTAssertNil(registry.end(for: guest))
            XCTAssertNil(try self.registry().end(for: guest))
        }
    }

    func testAFileThatCanOnlyBeRemovedIsRemovedForAnEndButNotForAnExpiry() throws {
        let registry = try registry()
        let (robin, _) = try admitted("Robin", in: registry, browser: "r")
        let made = try registry.add(name: "Priya", lasting: 7_200)
        try setWrites(possible: false)
        defer { try? setWrites(possible: true) }
        clock.move(3_600)
        XCTAssertEqual(registry.markExpired().map(\.name), ["Robin"])
        XCTAssertEqual(registry.saveEnds(orRemoveFile: false), .notSaved)
        XCTAssertNotNil(registry.share(made.share.id), "Robin's end costs Priya nothing")
        XCTAssertEqual(Set(registry.endsNotSaved().keys), [robin.id])
        _ = registry.markEnded([robin.id])
        guard case .everyoneEnded(let others) = registry.saveEnds(orRemoveFile: true) else {
            return XCTFail("the file must go")
        }
        XCTAssertEqual(others.map(\.name), ["Priya"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file))
    }

    func testAnOldFilePutBackRevivesNobody() throws {
        let registry = try registry()
        let (robin, robinGuest) = try admitted("Robin", in: registry, browser: "r")
        let (_, priyaGuest) = try admitted("Priya", in: registry, browser: "p")
        let old = try Data(contentsOf: URL(fileURLWithPath: file))
        try setWrites(possible: false)
        _ = registry.markEnded([robin.id])
        _ = registry.saveEnds(orRemoveFile: true)
        try setWrites(possible: true)
        try PrivateFile.replace(path: file, data: old)
        _ = registry.noticeExternalChanges()
        XCTAssertNil(registry.end(for: robinGuest))
        XCTAssertNil(registry.end(for: priyaGuest), "Priya was told it ended")
        XCTAssertEqual(registry.saveEnds(orRemoveFile: true), .saved)
        XCTAssertTrue(try self.registry().all().isEmpty)
    }

    func testSavingWithNothingToSaveTouchesNothing() throws {
        let registry = try registry()
        _ = try registry.add(name: "Robin", lasting: 3_600)
        try PrivateFile.replace(path: file, data: Data("not json".utf8))
        XCTAssertEqual(registry.saveEnds(orRemoveFile: true), .saved)
        XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8), "not json")
    }

    func testEndsPressedDuringOtherChangesAreNeverLost() throws {
        let registry = try registry()
        let shares = try (0..<20).map { try registry.add(name: "Guest \($0)", lasting: 3_600).share }
        DispatchQueue.concurrentPerform(iterations: 40) { index in
            let share = shares[index / 2]
            if index.isMultiple(of: 2) {
                _ = registry.markEnded([share.id])
            } else {
                _ = try? registry.extend(share.id, lasting: 7_200)
            }
        }
        XCTAssertTrue(registry.all().isEmpty)
        XCTAssertEqual(registry.saveEnds(orRemoveFile: true), .saved)
        XCTAssertTrue(try self.registry().all().isEmpty)
    }

    func testABrowserCannotBeLetInTwiceWithOneCookieAndItsLabelIsCleaned() throws {
        let registry = try registry()
        let (robin, _) = try admitted("Robin", in: registry, browser: "one")
        let priya = try registry.add(name: "Priya", lasting: 3_600)
        let hash = OAuthSecret.hash(priya.token)
        XCTAssertThrowsError(try registry.admit(browserHash: "one", label: "", link: hash, to: priya.share.id))
        XCTAssertEqual(registry.share(forBrowser: "one")?.id, robin.id)
        let share = try registry.admit(browserHash: "two", label: "Saf\u{1B}[2Jari" + String(repeating: "x", count: 500),
                                       link: hash, to: priya.share.id)
        let label = try XCTUnwrap(share.admission).label
        XCTAssertFalse(label.contains("\u{1B}"))
        XCTAssertLessThanOrEqual(label.count, TimingConstants.sharingMaxNameCharacters + 1)
    }

    // MARK: - The file

    func testAnEndWrittenByAnotherProcessIsNoticed() throws {
        let serve = try registry()
        let (robin, guest) = try admitted("Robin", in: serve, browser: "r")
        let (_, priya) = try admitted("Priya", in: serve, browser: "p")
        let command = try registry()
        _ = command.markEnded([robin.id])
        XCTAssertEqual(command.saveEnds(orRemoveFile: true), .saved)
        XCTAssertEqual(serve.noticeExternalChanges().map(\.name), ["Robin"])
        XCTAssertNil(serve.end(for: guest))
        XCTAssertNotNil(serve.end(for: priya))
        XCTAssertEqual(serve.noticeExternalChanges(), [], "told once")
    }

    func testAnEndByAnotherProcessFoundDuringAChangeIsStillReported() throws {
        let serve = try registry()
        let (robin, _) = try admitted("Robin", in: serve)
        let command = try registry()
        _ = command.markEnded([robin.id])
        _ = command.saveEnds(orRemoveFile: true)
        _ = try serve.add(name: "Priya", lasting: 60)
        XCTAssertEqual(serve.noticeExternalChanges().map(\.name), ["Robin"])
    }

    func testTheFileIsLookedAtOncePerInterval() throws {
        let serve = try registry(reloadInterval: 10)
        let (robin, _) = try admitted("Robin", in: serve)
        XCTAssertEqual(serve.noticeExternalChanges(), [], "the first look is at once")
        let command = try registry()
        _ = command.markEnded([robin.id])
        _ = command.saveEnds(orRemoveFile: true)
        XCTAssertEqual(serve.noticeExternalChanges(), [])
        clock.move(10)
        XCTAssertEqual(serve.noticeExternalChanges().map(\.name), ["Robin"])
    }

    func testAFileThatCannotBeReadRefusesEveryoneAndIsNotOverwritten() throws {
        let registry = try registry()
        let (_, guest) = try admitted("Robin", in: registry)
        let good = try Data(contentsOf: URL(fileURLWithPath: file))
        let text = try XCTUnwrap(String(data: good, encoding: .utf8))
        let newer = text.replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 2")
        XCTAssertNotEqual(newer, text)
        for bad in ["not json", newer] {
            try PrivateFile.replace(path: file, data: Data(bad.utf8))
            _ = registry.noticeExternalChanges()
            XCTAssertNil(registry.end(for: guest))
            XCTAssertThrowsError(try registry.add(name: "Priya", lasting: 60))
            XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8), bad)
            let started = try self.registry()
            XCTAssertTrue(started.isUnreadable, "serve starts, and lets nobody in")
            XCTAssertNil(started.end(for: guest))
            XCTAssertThrowsError(try started.add(name: "Priya", lasting: 60))
            XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8), bad)
            try PrivateFile.replace(path: file, data: good)
            XCTAssertEqual(started.noticeExternalChanges(), [])
            XCTAssertNotNil(started.end(for: guest), "and finds them once the file is repaired")
            try PrivateFile.replace(path: file, data: Data(bad.utf8))
        }
        try PrivateFile.replace(path: file, data: good)
        XCTAssertEqual(registry.noticeExternalChanges(), [])
        XCTAssertNotNil(registry.end(for: guest), "repaired, the share is the owner's again")
    }

    func testTheFileHoldsNoSecretAndIsPrivate() throws {
        let registry = try registry()
        let made = try registry.add(name: "Robin", lasting: 3_600)
        XCTAssertFalse(try String(contentsOfFile: file, encoding: .utf8).contains(made.token))
        let mode = { (path: String) in
            try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        }
        XCTAssertEqual(try mode(file), 0o600)
        XCTAssertEqual(try mode(directory), 0o700)
    }

    func testAMissingFileMeansNoGuest() throws {
        let registry = try registry()
        let (_, guest) = try admitted("Robin", in: registry)
        try PrivateFile.remove(path: file)
        XCTAssertEqual(registry.noticeExternalChanges().map(\.name), ["Robin"])
        XCTAssertNil(registry.end(for: guest))
    }
}
