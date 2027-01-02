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
// ABOUTME: Tests for the OAuth state on disk: the client store and the grant store, alone and shared by two processes.
// ABOUTME: Two store instances on one temporary directory stand for the running server and the `auth` command.

import XCTest
@testable import mirroir_mcp

final class OAuthStoreTests: XCTestCase {

    private var directory = ""
    private let clock = OAuthTestClock()
    private let mcp = ResourceIdentifier("https://phone.example.com/mcp")
    private let verifier = String(repeating: "abc123", count: 8)

    override func setUpWithError() throws {
        directory = NSTemporaryDirectory() + "oauth-store-" + UUID().uuidString
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: directory)
    }

    private func mode(_ path: String) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
    }

    private func clients() throws -> OAuthClientStore {
        try OAuthClientStore(directory: directory, reloadInterval: 0, now: clock.source)
    }

    private func grants(lifetimes: OAuthGrantStore.Lifetimes = .standard) throws -> OAuthGrantStore {
        try OAuthGrantStore(directory: directory, lifetimes: lifetimes, reloadInterval: 0, now: clock.source)
    }

    /// Issue a code and redeem it; returns the tokens.
    private func newGrant(_ store: OAuthGrantStore) throws -> TokenIssue {
        let code = store.issueCode(clientID: "app", redirectURI: "https://app/cb",
                                   codeChallenge: PKCE.challenge(for: verifier), scope: ["mcp"],
                                   resource: try XCTUnwrap(mcp))
        return try store.redeem(code: code, clientID: "app", redirectURI: "https://app/cb", verifier: verifier,
                                resource: nil).get()
    }

    // MARK: - Clients

    func testClientsPersistMode600InAMode700Directory() throws {
        let made = OAuthClient.machine(named: "ci", now: clock.now)
        try clients().add(made.client)
        let path = directory + "/" + OAuthStateFile.clientsFileName
        XCTAssertEqual(try mode(path), 0o600)
        XCTAssertEqual(try mode(directory), 0o700)
        XCTAssertEqual(try clients().client(id: made.client.clientID), made.client)
        let text = try String(contentsOfFile: path, encoding: .utf8)
        XCTAssertFalse(text.contains(made.secret), "only the secret's hash is stored")
        XCTAssertTrue(text.contains(OAuthSecret.hash(made.secret)))
    }

    func testADuplicateClientIsRefusedAndRemovalSaysWhetherItFoundOne() throws {
        let store = try clients()
        let made = OAuthClient.machine(named: "ci", now: clock.now)
        try store.add(made.client)
        XCTAssertThrowsError(try store.add(made.client)) {
            XCTAssertEqual($0 as? OAuthClientStore.ChangeError, .duplicateID(made.client.clientID))
        }
        XCTAssertTrue(try store.remove(id: made.client.clientID))
        XCTAssertFalse(try store.remove(id: made.client.clientID))
        XCTAssertEqual(store.all(), [])
    }

    func testTwoProcessesNeverUndoEachOthersChanges() throws {
        let server = try clients()
        let cli = try clients()
        let first = OAuthClient.machine(named: "one", now: clock.now).client
        let second = OAuthClient.machine(named: "two", now: clock.now).client
        try cli.add(first)
        try server.add(second)
        XCTAssertEqual(Set(try clients().all().map(\.clientID)), [first.clientID, second.clientID],
                       "the server's write re-read the CLI's first")
        XCTAssertNotNil(server.client(id: first.clientID), "the server notices the CLI's client")
        try cli.remove(id: second.clientID)
        XCTAssertNil(server.client(id: second.clientID), "and its removal")
    }

    func testALookupLooksAtTheFileAtMostOncePerInterval() throws {
        let server = try OAuthClientStore(directory: directory, reloadInterval: 1, now: clock.source,
                                          uptime: clock.uptime)
        XCTAssertNil(server.client(id: "x"))
        let made = OAuthClient.machine(named: "late", now: clock.now).client
        try clients().add(made)
        XCTAssertNil(server.client(id: made.clientID), "within the interval the file is not looked at")
        clock.advance(1)
        XCTAssertNotNil(server.client(id: made.clientID))
    }

    func testAStateFileOthersCanReadIsRefused() throws {
        try clients().add(OAuthClient.machine(named: "ci", now: clock.now).client)
        let path = directory + "/" + OAuthStateFile.clientsFileName
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        XCTAssertThrowsError(try clients()) {
            XCTAssertEqual($0 as? PrivateFile.LoadError, .permissionsTooOpen(path, mode: 0o644))
        }
    }

    func testAMalformedStateFileIsNamed() throws {
        let path = directory + "/" + OAuthStateFile.grantsFileName
        try PrivateFile.replace(path: path, data: Data("not json".utf8))
        XCTAssertThrowsError(try grants()) {
            XCTAssertEqual($0 as? OAuthStateFile.StateError, .malformed(path))
        }
    }

    // MARK: - Grants

    func testAGrantPersistsHashesOnlyAndAccessTokensDieWithTheProcess() throws {
        let store = try grants()
        let issued = try newGrant(store)
        let path = directory + "/" + OAuthStateFile.grantsFileName
        XCTAssertEqual(try mode(path), 0o600)
        let text = try String(contentsOfFile: path, encoding: .utf8)
        let refresh = try XCTUnwrap(issued.refreshToken)
        XCTAssertFalse(text.contains(refresh) || text.contains(issued.accessToken))
        XCTAssertTrue(text.contains(OAuthSecret.hash(refresh)))

        let mcp = try XCTUnwrap(mcp)
        guard case .valid = store.verify(bearer: issued.accessToken, for: mcp) else { return XCTFail("valid") }
        let restarted = try grants()
        XCTAssertEqual(restarted.verify(bearer: issued.accessToken, for: mcp), .invalid,
                       "access tokens live in memory only")
        let renewed = try restarted.refresh(token: refresh, clientID: "app", scope: nil, resource: nil).get()
        guard case .valid = restarted.verify(bearer: renewed.accessToken, for: mcp) else {
            return XCTFail("the refresh family survived the restart")
        }
    }

    func testARevocationByTheOtherProcessReachesVerifyAndTheHooks() throws {
        let server = try grants()
        let issued = try newGrant(server)
        let revoked = Recorded()
        server.onRevoke { revoked.add($0) }
        let cli = try grants()
        XCTAssertEqual(cli.revoke(token: try XCTUnwrap(issued.refreshToken), clientID: "app"), .revoked)
        XCTAssertEqual(server.verify(bearer: issued.accessToken, for: try XCTUnwrap(mcp)), .invalid)
        XCTAssertEqual(revoked.values.count, 1, "the server tells its hooks about the vanished grant")
    }

    func testARevocationThatCannotBeSavedStillReachesVerifyAndTheHooks() throws {
        let store = try grants()
        let issue = try newGrant(store)
        let grantID = try XCTUnwrap(store.all().first).grantID
        let heard = Recorded()
        store.onRevoke { heard.add($0) }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory) }
        XCTAssertEqual(store.revoke(token: issue.accessToken, clientID: "app"), .revoked)
        XCTAssertEqual(heard.values, [grantID], "the viewer session must be told to close")
        XCTAssertEqual(store.verify(bearer: issue.accessToken, for: try XCTUnwrap(mcp)), .invalid)
    }

    func testAnUnreadableGrantsFileWithdrawsTheGrantsInMemory() throws {
        let server = try grants()
        let issued = try newGrant(server)
        let revoked = Recorded()
        server.onRevoke { revoked.add($0) }
        try PrivateFile.replace(path: directory + "/" + OAuthStateFile.grantsFileName, data: Data("not json".utf8))
        XCTAssertEqual(server.verify(bearer: issued.accessToken, for: try XCTUnwrap(mcp)), .invalid,
                       "a damaged file must not leave a revoked grant working")
        XCTAssertEqual(revoked.values.count, 1)
    }

    func testTheRefreshWindowSlidesButNeverPassesTheFamilyCap() throws {
        let lifetimes = OAuthGrantStore.Lifetimes(code: 60, accessToken: 10, refreshToken: 100, family: 250)
        let store = try grants(lifetimes: lifetimes)
        var refresh = try XCTUnwrap(try newGrant(store).refreshToken)
        clock.advance(90)
        refresh = try XCTUnwrap(try store.refresh(token: refresh, clientID: "app", scope: nil, resource: nil)
            .get().refreshToken)
        clock.advance(90)
        refresh = try XCTUnwrap(try store.refresh(token: refresh, clientID: "app", scope: nil, resource: nil)
            .get().refreshToken)
        clock.advance(75)
        XCTAssertEqual(store.refresh(token: refresh, clientID: "app", scope: nil, resource: nil),
                       .failure(OAuthError(.invalidGrant, "Unknown or expired refresh token.")),
                       "250 s after the grant was made, the family is over")
    }

    func testUsedRefreshTokensAreRememberedInABoundedWindow() throws {
        let store = try grants()
        var refresh = try XCTUnwrap(try newGrant(store).refreshToken)
        var used: [String] = []
        for _ in 0..<(OAuthGrantStore.retiredRefreshWindow + 8) {
            used.append(refresh)
            refresh = try XCTUnwrap(try store.refresh(token: refresh, clientID: "app", scope: nil, resource: nil)
                .get().refreshToken)
        }
        let saved = try String(contentsOfFile: directory + "/grants.json", encoding: .utf8)
        let remembered = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(saved.utf8)) as? [String: Any])
        let grant = try XCTUnwrap((remembered["grants"] as? [[String: Any]])?.first)
        XCTAssertEqual((grant["retiredRefreshHashes"] as? [String])?.count, OAuthGrantStore.retiredRefreshWindow)
        XCTAssertEqual(store.refresh(token: used[0], clientID: "app", scope: nil, resource: nil),
                       .failure(OAuthError(.invalidGrant, "Unknown or expired refresh token.")),
                       "a token older than the window is refused, without revoking")
        XCTAssertEqual(store.refresh(token: try XCTUnwrap(used.last), clientID: "app", scope: nil, resource: nil),
                       .failure(OAuthError(.invalidGrant, "The refresh token was already used.")),
                       "a recent one still revokes the grant")
    }

    func testASpentCodeFromAnotherClientRevokesNothing() throws {
        let store = try grants()
        let code = store.issueCode(clientID: "app", redirectURI: "https://app/cb",
                                   codeChallenge: PKCE.challenge(for: verifier), scope: ["mcp"],
                                   resource: try XCTUnwrap(mcp))
        let issued = try store.redeem(code: code, clientID: "app", redirectURI: "https://app/cb", verifier: verifier,
                                      resource: nil).get()
        XCTAssertEqual(store.redeem(code: code, clientID: "other", redirectURI: "https://app/cb", verifier: verifier,
                                    resource: nil),
                       .failure(OAuthError(.invalidGrant, "Unknown authorization code for this client.")),
                       "another client is told what an unknown code is told")
        guard case .valid = store.verify(bearer: issued.accessToken, for: try XCTUnwrap(mcp)) else {
            return XCTFail("the grant survives another client's replay")
        }
        XCTAssertEqual(store.redeem(code: code, clientID: "app", redirectURI: "https://app/cb", verifier: verifier,
                                    resource: nil),
                       .failure(OAuthError(.invalidGrant, "The authorization code was already used.")),
                       "the grant's own client replaying it still revokes it")
        XCTAssertEqual(store.verify(bearer: issued.accessToken, for: try XCTUnwrap(mcp)), .invalid)
    }

    func testAUsedRefreshTokenFromAnotherClientRevokesNothing() throws {
        let store = try grants()
        let used = try XCTUnwrap(try newGrant(store).refreshToken)
        let current = try XCTUnwrap(try store.refresh(token: used, clientID: "app", scope: nil, resource: nil)
            .get().refreshToken)
        XCTAssertEqual(store.refresh(token: used, clientID: "other", scope: nil, resource: nil),
                       .failure(OAuthError(.invalidGrant, "Unknown or expired refresh token.")),
                       "another client is told what an unknown token is told")
        guard case .success = store.refresh(token: current, clientID: "app", scope: nil, resource: nil) else {
            return XCTFail("the grant survives another client's replay")
        }
    }

    func testAnUnusedRefreshTokenExpires() throws {
        let store = try grants(lifetimes: OAuthGrantStore.Lifetimes(code: 60, accessToken: 10, refreshToken: 100,
                                                                    family: 1_000))
        let refresh = try XCTUnwrap(try newGrant(store).refreshToken)
        clock.advance(101)
        guard case .failure(let error) = store.refresh(token: refresh, clientID: "app", scope: nil, resource: nil)
        else { return XCTFail("expired") }
        XCTAssertEqual(error.code, .invalidGrant)
    }

    func testAnAccessTokenExpires() throws {
        let store = try grants(lifetimes: OAuthGrantStore.Lifetimes(code: 60, accessToken: 10, refreshToken: 100,
                                                                    family: 1_000))
        let issued = try newGrant(store)
        clock.advance(11)
        XCTAssertEqual(store.verify(bearer: issued.accessToken, for: try XCTUnwrap(mcp)), .invalid)
    }

    func testClientTokensAreNotPersistedAndRevokeOnlyThemselves() throws {
        let store = try grants()
        let mcp = try XCTUnwrap(mcp)
        let first = store.issueClientToken(clientID: "m2m", scope: ["mcp"], resource: mcp)
        let second = store.issueClientToken(clientID: "m2m", scope: ["mcp"], resource: mcp)
        XCTAssertNil(first.refreshToken)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory + "/" + OAuthStateFile.grantsFileName))
        guard case .valid(let summary) = store.verify(bearer: first.accessToken, for: mcp) else {
            return XCTFail("valid")
        }
        XCTAssertEqual(summary.grantID, OAuthGrantStore.clientGrantPrefix + "m2m")
        XCTAssertEqual(store.revoke(token: first.accessToken, clientID: "other"), .otherClient)
        XCTAssertEqual(store.revoke(token: first.accessToken, clientID: "m2m"), .revoked)
        XCTAssertEqual(store.verify(bearer: first.accessToken, for: mcp), .invalid)
        guard case .valid = store.verify(bearer: second.accessToken, for: mcp) else {
            return XCTFail("the other token is untouched")
        }
    }
}

/// Collects grant ids from a revoke hook.
private final class Recorded: @unchecked Sendable {
    private let lock = NSLock()
    private var collected: [String] = []
    func add(_ value: String) { lock.withLock { collected.append(value) } }
    var values: [String] { lock.withLock { collected } }
}
