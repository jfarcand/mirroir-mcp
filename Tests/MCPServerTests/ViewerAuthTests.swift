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
// ABOUTME: Tests for the viewer's secrets and brakes: the VNC password file, the wrong-password throttle, the viewer call scope.
// ABOUTME: The scope tests prove a viewer call is size-checked against its own frame and never writes WindowSizeLedger.

import CoreGraphics
import XCTest
import HelperLib
@testable import mirroir_mcp

final class ViewerAuthTests: XCTestCase {

    private var directory: String!

    override func setUpWithError() throws {
        directory = NSTemporaryDirectory() + "viewer-auth-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        chmod(directory, 0o700)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(atPath: directory)
    }

    // MARK: - Password file

    func testAGeneratedPasswordIsEightUnambiguousCharacters() {
        for _ in 0..<50 {
            let password = ViewerPassword.generate()
            XCTAssertEqual(password.count, 8)
            XCTAssertTrue(password.allSatisfy { ViewerPassword.alphabet.contains($0) }, password)
            XCTAssertFalse(password.contains { "0O1lI".contains($0) }, password)
        }
    }

    func testCreateThenLoadReadsItBackFromAPrivateFile() throws {
        let path = directory + "/viewer-password"
        XCTAssertTrue(try ViewerPassword.create(path: path))
        XCTAssertFalse(try ViewerPassword.create(path: path), "an existing file is left alone")
        var info = stat()
        XCTAssertEqual(stat(path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        XCTAssertEqual(try ViewerPassword.load(path: path).count, ViewerPassword.length)
    }

    func testAPasswordOthersCanReadIsRefused() throws {
        let path = directory + "/viewer-password"
        XCTAssertTrue(try ViewerPassword.create(path: path))
        chmod(path, 0o644)
        XCTAssertThrowsError(try ViewerPassword.load(path: path)) {
            XCTAssertEqual($0 as? PrivateFile.LoadError, .permissionsTooOpen(path, mode: 0o644))
        }
    }

    func testAShortPasswordOrASymlinkIsRefused() throws {
        let short = directory + "/short"
        XCTAssertTrue(try PrivateFile.create(path: short, secret: "abc"))
        XCTAssertThrowsError(try ViewerPassword.load(path: short)) {
            XCTAssertEqual($0 as? PrivateFile.LoadError, .tooShort(short, minimum: 8))
        }
        let real = directory + "/real"
        XCTAssertTrue(try ViewerPassword.create(path: real))
        let link = directory + "/link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
        XCTAssertThrowsError(try ViewerPassword.load(path: link)) {
            XCTAssertEqual($0 as? PrivateFile.LoadError, .notRegularFile(link))
        }
    }

    // MARK: - Throttle

    private final class Clock: @unchecked Sendable {
        var now: TimeInterval = 1_000
    }

    func testEachWrongPasswordDoublesTheDelayUpToTheCap() {
        let throttle = AuthThrottle(baseDelay: 0.5, maxDelay: 2, lockoutThreshold: 10, maxPending: 10)
        let delays = (0..<4).map { _ -> TimeInterval in
            XCTAssertEqual(throttle.begin(), .admitted)
            return throttle.end(.failed)
        }
        XCTAssertEqual(delays, [0.5, 1, 2, 2])
    }

    func testTheLockoutRefusesEveryoneThenDoubles() {
        let clock = Clock()
        let throttle = AuthThrottle(baseDelay: 0, maxDelay: 0, lockoutThreshold: 3, lockoutSeconds: 60,
                                          maxLockoutSeconds: 600, maxPending: 10, now: { clock.now })
        for _ in 0..<3 {
            XCTAssertEqual(throttle.begin(), .admitted)
            throttle.end(.failed)
        }
        guard case .refused(let reason, _) = throttle.begin() else { return XCTFail("locked out") }
        XCTAssertTrue(reason.contains("60 s"), reason)
        clock.now += 61
        XCTAssertEqual(throttle.begin(), .admitted)
        throttle.end(.failed)
        guard case .refused(let second, _) = throttle.begin() else { return XCTFail("one more failure locks again") }
        XCTAssertTrue(second.contains("120 s"), second)
    }

    func testARefusalNamesHowLongToWait() {
        let clock = Clock()
        let throttle = AuthThrottle(baseDelay: 4, maxDelay: 4, lockoutThreshold: 10, maxPending: 1,
                                    now: { clock.now })
        XCTAssertEqual(throttle.begin(), .admitted)
        guard case .refused(_, let busy) = throttle.begin() else { return XCTFail("one at a time") }
        XCTAssertEqual(busy, AuthThrottle.minimumRetryAfter, "an attempt in progress: try again shortly")
        throttle.end(.failed)
        guard case .refused(_, let held) = throttle.begin() else { return XCTFail("held for the delay") }
        XCTAssertEqual(held, 4, "the failure delay is the wait")

        let locking = AuthThrottle(baseDelay: 0, maxDelay: 0, lockoutThreshold: 1, lockoutSeconds: 90,
                                   maxPending: 1, now: { clock.now })
        XCTAssertEqual(locking.begin(), .admitted)
        locking.end(.failed)
        clock.now += 30
        guard case .refused(_, let locked) = locking.begin() else { return XCTFail("locked out") }
        XCTAssertEqual(locked, 60, "a lockout names what is left of it")
    }

    func testTheRightPasswordClearsTheCount() {
        let throttle = AuthThrottle(baseDelay: 1, maxDelay: 8, lockoutThreshold: 3, maxPending: 10)
        _ = throttle.begin()
        throttle.end(.failed)
        _ = throttle.begin()
        throttle.end(.succeeded)
        _ = throttle.begin()
        XCTAssertEqual(throttle.end(.failed), 1, "the delay starts over")
    }

    func testParallelAttemptsWaitTheirTurnEvenThroughAFailureDelay() {
        let throttle = AuthThrottle(baseDelay: 0.3, maxDelay: 0.3, lockoutThreshold: 10, maxPending: 1)
        XCTAssertEqual(throttle.begin(), .admitted)
        guard case .refused = throttle.begin() else { return XCTFail("one attempt at a time") }
        throttle.end(.failed)
        guard case .refused = throttle.begin() else { return XCTFail("the slot is held during the delay") }
        XCTAssertTrue(waitUntil { throttle.pendingCount == 0 })
        XCTAssertEqual(throttle.begin(), .admitted)
        throttle.end(.abandoned)
        XCTAssertEqual(throttle.pendingCount, 0)
    }

    // MARK: - Viewer call scope

    func testAViewerCallIsJudgedAgainstItsFrameNotTheAgentsRead() {
        let target = "viewer-scope-\(UUID().uuidString)"
        WindowSizeLedger.record(target: target, size: CGSize(width: 400, height: 900))
        defer { WindowSizeLedger.forget(target: target) }
        let portrait = CGSize(width: 400, height: 900)
        let landscape = CGSize(width: 900, height: 400)
        ViewerCallScope.$current.withValue(ViewerCallScope.Call(frameWindowSize: landscape)) {
            XCTAssertNil(WindowSizeLedger.refusal(target: target, current: landscape),
                         "the viewer saw the window as it is, whatever the agent read")
            XCTAssertNotNil(WindowSizeLedger.refusal(target: target, current: portrait),
                            "the window changed since the viewer's frame")
        }
        XCTAssertNotNil(WindowSizeLedger.refusal(target: target, current: landscape),
                        "the agent's own check is untouched")
    }

    func testAViewerCallNeverWritesTheLedger() {
        let target = "viewer-ledger-\(UUID().uuidString)"
        WindowSizeLedger.record(target: target, size: CGSize(width: 400, height: 900))
        defer { WindowSizeLedger.forget(target: target) }
        ViewerCallScope.$current.withValue(ViewerCallScope.Call(frameWindowSize: nil)) {
            WindowSizeLedger.record(target: target, size: CGSize(width: 900, height: 400))
        }
        XCTAssertEqual(WindowSizeLedger.lastRead(target: target), CGSize(width: 400, height: 900))
    }
}
