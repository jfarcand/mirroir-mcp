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
// ABOUTME: Tests that a guest's sign-in ends with their share, at every step: exchange, refresh and check.
// ABOUTME: Also that one guest's tokens say nothing about another's share, and that the owner's store is left alone.

import HelperLib
import XCTest
@testable import mirroir_mcp

final class GuestGrantTests: XCTestCase {

    /// A clock the test moves. Its lock makes it safe to read from any thread.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_800_000_000)
        var now: Date { lock.withLock { date } }
        func move(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
    }

    private static let verifier = String(repeating: "v", count: 43)
    private static let redirect = "https://mac.example/watch/signed-in"

    private var directory = ""
    private let clock = Clock()
    private var registry: ShareRegistry!
    private var store: OAuthGrantStore!
    private var watch: ResourceIdentifier!

    override func setUpWithError() throws {
        directory = NSTemporaryDirectory() + "mirroir-guest-grants-" + UUID().uuidString
        watch = try XCTUnwrap(ResourceIdentifier("https://mac.example/watch"))
        let clock = clock
        registry = try ShareRegistry(directory: directory, reloadInterval: 0, now: { clock.now })
        store = try makeStore()
    }

    override func tearDownWithError() throws {
        guard FileManager.default.fileExists(atPath: directory) else { return }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)
        try FileManager.default.removeItem(atPath: directory)
    }

    private func makeStore(registry other: ShareRegistry? = nil) throws -> OAuthGrantStore {
        let clock = clock
        return try OAuthGrantStore.guests(of: other ?? registry, in: directory, reloadInterval: 0, now: { clock.now })
    }

    private func letIn(_ name: String, lasting seconds: Int = 4 * 3_600) throws -> GuestIdentity {
        let made = try registry.add(name: name, lasting: seconds)
        return try letIn(to: made.share.id, token: made.token)
    }

    private func letIn(to id: ShareID, token: String) throws -> GuestIdentity {
        let share = try registry.admit(browserHash: UUID().uuidString, label: "", link: OAuthSecret.hash(token), to: id)
        return GuestIdentity(share: id, admission: try XCTUnwrap(share.admission).id)
    }

    private func code(for grantID: String) throws -> String {
        store.issueCode(clientID: "guest", redirectURI: Self.redirect,
                        codeChallenge: PKCE.challenge(for: Self.verifier), scope: ["watch"], resource: watch,
                        grantID: grantID)
    }

    private func redeem(_ code: String) -> Result<TokenIssue, OAuthError> {
        store.redeem(code: code, clientID: "guest", redirectURI: Self.redirect, verifier: Self.verifier, resource: watch)
    }

    private func signIn(_ guest: GuestIdentity) throws -> TokenIssue {
        try redeem(try code(for: GuestGrantID.make(for: guest))).get()
    }

    private func refresh(_ issue: TokenIssue, in other: OAuthGrantStore? = nil) throws -> Result<TokenIssue, OAuthError> {
        (other ?? store).refresh(token: try XCTUnwrap(issue.refreshToken), clientID: "guest", scope: nil, resource: nil)
    }

    private func works(_ issue: TokenIssue) -> Bool {
        if case .valid = store.verify(bearer: issue.accessToken, for: watch) { return true }
        return false
    }

    private func assertRefused(_ result: Result<TokenIssue, OAuthError>, line: UInt = #line) {
        guard case .failure(let error) = result else { return XCTFail("must be refused", line: line) }
        XCTAssertEqual(error.code, .invalidGrant, line: line)
    }

    func testATokenIsGoodForItsResourceOnlyAndNeverPastTheShare() throws {
        let issue = try signIn(try letIn("Robin", lasting: 600))
        XCTAssertTrue(works(issue))
        XCTAssertEqual(issue.expiresIn, 600, "shorter than a token's usual hour")
        for path in ["rfb", "mcp"] {
            let other = try XCTUnwrap(ResourceIdentifier("https://mac.example/" + path))
            XCTAssertEqual(store.verify(bearer: issue.accessToken, for: other), .invalid)
        }
        clock.move(600)
        XCTAssertFalse(works(issue))
        assertRefused(try refresh(issue))
    }

    func testAnEndStopsTokensRefreshesAndCodesAtOnceAndOnlyForThatGuest() throws {
        let robin = try letIn("Robin")
        let priya = try letIn("Priya")
        let (robins, priyas) = (try signIn(robin), try signIn(priya))
        let waiting = try code(for: GuestGrantID.make(for: robin))
        _ = registry.markEnded([robin.share])
        XCTAssertFalse(works(robins))
        assertRefused(try refresh(robins))
        assertRefused(redeem(waiting))
        XCTAssertTrue(works(priyas))
        XCTAssertNoThrow(try refresh(priyas).get())
    }

    func testAReplacedBrowserStaysOutAfterARestartThoughItsSignInIsStillInTheFile() throws {
        let first = try letIn("Robin")
        let old = try signIn(first)
        let link = try registry.newLink(for: first.share)
        let second = try letIn(to: first.share, token: link.token)
        XCTAssertFalse(works(old))
        let new = try signIn(second)
        XCTAssertTrue(works(new))
        XCTAssertTrue(try String(contentsOfFile: directory + "/" + SharingStateFile.guestGrantsFileName, encoding: .utf8)
            .contains(OAuthSecret.hash(try XCTUnwrap(old.refreshToken))))
        let clock = clock
        let again = try ShareRegistry(directory: directory, reloadInterval: 0, now: { clock.now })
        assertRefused(try refresh(old, in: try makeStore(registry: again)))
    }

    func testMoreTimeReachesABrowserAlreadySignedIn() throws {
        let guest = try letIn("Robin", lasting: 600)
        let issue = try signIn(guest)
        _ = try registry.extend(guest.share, lasting: 7_200)
        clock.move(700)
        XCTAssertFalse(works(issue), "the token keeps the end it was given")
        XCTAssertTrue(works(try refresh(issue).get()), "and its refresh gets the new one")
    }

    func testAGrantIDThatNamesNoGuestIsRefused() throws {
        for id in [OAuthGrantStore.newGrantID(), "guest:x:y:z",
                   GuestGrantID.make(for: GuestIdentity(share: ShareID(), admission: UUID()))] {
            assertRefused(redeem(try code(for: id)))
        }
    }

    func testSigningInAgainAndAgainKeepsAFewSignInsAndCutsNobody() throws {
        let heard = WithdrawnGrants()
        store.onRevoke { heard.add($0) }
        let priyas = try signIn(try letIn("Priya"))
        let robin = try letIn("Robin")
        var issues: [TokenIssue] = []
        for _ in 0..<(TimingConstants.sharingGrantsPerGuest + 3) {
            issues.append(try signIn(robin))
            clock.move(1)
        }
        XCTAssertEqual(store.all().count, TimingConstants.sharingGrantsPerGuest + 1)
        XCTAssertEqual(issues.map(works).filter { $0 }.count, TimingConstants.sharingGrantsPerGuest)
        XCTAssertTrue(works(try XCTUnwrap(issues.last)))
        XCTAssertTrue(works(priyas))
        XCTAssertEqual(heard.values, [], "a dropped sign-in must not close the guest's page")
    }

    func testWithdrawingOneGuestWorksWhenNothingCanBeWritten() throws {
        let robin = try letIn("Robin")
        let (robins, priyas) = (try signIn(robin), try signIn(try letIn("Priya")))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory)
        XCTAssertEqual(store.withdraw { GuestGrantID.guest(of: $0)?.share == robin.share }.count, 1)
        XCTAssertFalse(works(robins))
        XCTAssertTrue(works(priyas))
    }

    func testTheApplicationsFileIsNeverTouched() throws {
        _ = try signIn(try letIn("Robin"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory + "/" + OAuthStateFile.grantsFileName))
        XCTAssertEqual(try OAuthGrantStore.storedGrantIDs(in: directory), [])
    }
}

/// Collects grant ids from a revoke hook.
private final class WithdrawnGrants: @unchecked Sendable {
    private let lock = NSLock()
    private var collected: [String] = []
    func add(_ value: String) { lock.withLock { collected.append(value) } }
    var values: [String] { lock.withLock { collected } }
}
