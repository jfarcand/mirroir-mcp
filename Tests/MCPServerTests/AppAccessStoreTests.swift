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
// ABOUTME: access.json over a real OAuth state directory: the first open, two processes, damage, and what an approval stores.
// ABOUTME: Everything a grant may do is asked of the running authorization server, as the gate asks it.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class AppAccessStoreTests: XCTestCase {

    private var fixture: OAuthTestServer!
    private var path: String { fixture.directory + "/" + AppAccessStore.fileName }
    /// What this Mac holds before a server that knows the rules has run.
    private func forgetTheRules() throws {
        for name in [AppAccessStore.fileName, AppAccessStore.markName] {
            try FileManager.default.removeItem(atPath: fixture.directory + "/" + name)
        }
    }

    override func setUpWithError() throws { fixture = try OAuthTestServer() }
    override func tearDown() { fixture = nil }

    /// Approve the default request and return the grant's id.
    @discardableResult
    private func grant() throws -> String {
        let before = Set(fixture.context.grants.all().map(\.grantID))
        XCTAssertEqual(fixture.exchange(try fixture.code()).status, 200)
        return try XCTUnwrap(fixture.context.grants.all().map(\.grantID).first { !before.contains($0) })
    }

    private func tick() { fixture.clock.advance(TimeInterval(TimingConstants.oauthStateReloadIntervalSeconds)) }

    func testAnAppJustAllowedMayOnlyLook() throws {
        let id = try grant()
        XCTAssertEqual(fixture.server.rules(for: id), .lookOnly)
        XCTAssertNotNil(try AppAccessStore(directory: fixture.directory).access(of: id), "the choice is stored")
    }

    func testAppsAllowedBeforeTheRulesKeepEverythingAndLaterOnesDoNot() throws {
        let earlier = try grant()
        try forgetTheRules()
        let store = try AppAccessStore(directory: fixture.directory, starts: true)
        XCTAssertEqual(store.rules(for: earlier), .everything)
        XCTAssertEqual(store.rules(for: "grant-unknown"), .lookOnly)
        let later = try grant()
        XCTAssertEqual(try AppAccessStore(directory: fixture.directory).rules(for: later), .lookOnly)
        XCTAssertEqual(try AppAccessStore(directory: fixture.directory).rules(for: earlier), .everything,
                       "opening it again changes nothing")
    }

    func testLookingFromTheMenuAppBeforeTheAgentIsUpdatedCostsNoAppItsAccess() throws {
        let first = try grant()
        let between = try grant()
        try forgetTheRules()
        let looking = try AppAccessStore(directory: fixture.directory)
        XCTAssertFalse(looking.isStarted)
        XCTAssertEqual(looking.rules(for: first), .everything, "the running agent knows no rules")
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        let updated = try AppAccessStore(directory: fixture.directory, starts: true)
        XCTAssertEqual(updated.rules(for: between), .everything)
    }

    func testAChangeBeforeTheAgentIsUpdatedKeepsTheOtherAppsAndSaysItWaits() throws {
        let first = try grant()
        let second = try grant()
        try forgetTheRules()
        let said = try AuthCommand.perform(.setAccess(grantID: first, level: .lookOnly), directory: fixture.directory)
        XCTAssertTrue(said.contains("until one does, every application may do everything"), said)
        let updated = try AppAccessStore(directory: fixture.directory, starts: true)
        XCTAssertEqual(updated.rules(for: first), .lookOnly)
        XCTAssertEqual(updated.rules(for: second), .everything)
    }

    func testARequestWithARealTokenCarriesTheRulesOfItsGrantToTheCall() throws {
        let answer = fixture.exchange(try fixture.code())
        let token = try XCTUnwrap(try OAuthTestServer.json(answer)["access_token"] as? String)
        let grant = try XCTUnwrap(fixture.context.grants.all().first)
        let config = MCPHTTPEndpoint.Config(
            gate: AccessGate(credential: .oauth(
                verifier: fixture.server, resource: try XCTUnwrap(ResourceIdentifier(grant.resource)),
                metadataURL: try XCTUnwrap(URL(string: "https://phone.example.com/metadata")), scope: "mcp")),
            allowedOrigins: [])
        func rulesOfACall() throws -> CallerRules? {
            var rules: CallerRules?
            _ = MCPHTTPEndpoint.respond(
                to: HTTPRequest(method: "POST", path: "/mcp",
                                headers: ["authorization": "Bearer " + token, "content-type": "application/json"],
                                body: Data(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#.utf8)),
                config: config, channel: RecordingExchangeChannel()) { _, call in
                    rules = call.callerRules?()
                    return nil
                }
            return rules
        }
        XCTAssertEqual(try rulesOfACall(), .lookOnly)
        try AppAccessStore(directory: fixture.directory).set(AppAccess(rules: .everything), for: grant.grantID)
        tick()
        XCTAssertEqual(try rulesOfACall(), .everything)
    }

    func testAChangeByTheMenuAppReachesTheRunningServer() throws {
        let id = try grant()
        let rules = CallerRules(level: .chosen, otherApps: false, apps: [.init("Notes", opens: true)])
        try AppAccessStore(directory: fixture.directory).set(AppAccess(name: "Marie", rules: rules), for: id)
        tick()
        XCTAssertEqual(fixture.server.rules(for: id), rules)
    }

    func testADamagedFileLeavesEveryAppLookingOnlyAndIsNotOverwritten() throws {
        let id = try grant()
        try AppAccessStore(directory: fixture.directory).set(AppAccess(rules: .everything), for: id)
        tick()
        XCTAssertEqual(fixture.server.rules(for: id), .everything)
        let damage = Data("not json, and longer than the file was before it".utf8)
        try damage.write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        tick()
        XCTAssertEqual(fixture.server.rules(for: id), .lookOnly)
        XCTAssertThrowsError(try fixture.context.access.set(AppAccess(rules: .everything), for: id))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), damage)
    }

    func testAMissingFileOnceTheRulesApplyLeavesEveryAppLookingOnly() throws {
        let id = try grant()
        try AppAccessStore(directory: fixture.directory).set(AppAccess(rules: .everything), for: id)
        try FileManager.default.removeItem(atPath: path)
        XCTAssertEqual(try AppAccessStore(directory: fixture.directory).rules(for: id), .lookOnly)
        XCTAssertEqual(try AppAccessStore(directory: fixture.directory, starts: true).rules(for: id), .lookOnly)
    }

    func testAWithdrawnAppAndOneWhoseClientIsGoneMayDoNothing() throws {
        let id = try grant()
        let client = try XCTUnwrap(fixture.context.grants.all().first).clientID
        _ = try fixture.context.grants.revoke(grantID: id)
        XCTAssertEqual(fixture.server.rules(for: id), .removed)
        let other = try grant()
        XCTAssertEqual(fixture.server.rules(for: other), .lookOnly)
        _ = try fixture.context.clients.remove(id: client)
        XCTAssertEqual(fixture.server.rules(for: other), .removed)
    }

    func testAnAppWithdrawnFromAnotherProcessMayDoNothingWithNoRequestInBetween() throws {
        let id = try grant()
        _ = try OAuthGrantStore(directory: fixture.directory).revoke(grantID: id)
        tick()
        XCTAssertEqual(fixture.server.rules(for: id), .removed)
    }

    func testRemovingAClientWithdrawsItsGrants() throws {
        try grant()
        let client = try XCTUnwrap(fixture.context.grants.all().first).clientID
        _ = try AuthCommand.perform(.removeClient(id: client), directory: fixture.directory)
        XCTAssertTrue(try OAuthGrantStore(directory: fixture.directory).all().isEmpty)
    }

    func testRevokingAnAppForgetsItsRules() throws {
        let id = try grant()
        _ = try fixture.context.grants.revoke(grantID: id)
        XCTAssertNil(try AppAccessStore(directory: fixture.directory).access(of: id))
    }

    func testAMachineClientMayDoEverythingUntilItIsRemoved() throws {
        let id = try fixture.addMachineClient().id
        XCTAssertEqual(fixture.server.rules(for: OAuthGrantStore.clientGrantPrefix + id), .everything)
        XCTAssertTrue(try fixture.context.clients.remove(id: id))
        XCTAssertEqual(fixture.server.rules(for: OAuthGrantStore.clientGrantPrefix + id), .removed)
    }

    func testWhatTheOwnerChoseWhileItWaitedIsWhatTheAppGets() throws {
        let desk = fixture.approvals.desk
        let waiter = try fixture.approvals.enter()
        let asked = fixture.get(OAuthMetadata.authorizePath, query: OAuthTestServer.authorizeParameters())
        let handle = try XCTUnwrap(OAuthTestServer.handle(in: asked))
        let summary = try XCTUnwrap(desk.owner.pending().first)
        XCTAssertEqual(summary.rules, .lookOnly, "nothing chosen yet")
        XCTAssertFalse(desk.owner.choose(.everything, code: "AAAA-AAAA", as: waiter))
        XCTAssertTrue(desk.owner.choose(.chosen, code: summary.code, as: waiter))
        XCTAssertEqual(desk.owner.pending().first?.rules, .chosen)
        XCTAssertEqual(desk.browser.submit(handle: handle, typed: summary.code), .answered)
        let answer = fixture.follow(asked)
        let code = try XCTUnwrap(OAuthTestServer.redirectParameters(answer)["code"])
        XCTAssertEqual(fixture.exchange(code).status, 200)
        XCTAssertEqual(fixture.server.rules(for: try XCTUnwrap(fixture.context.grants.all().first).grantID), .chosen)
    }

    // MARK: - auth access

    func testAuthAccessChangesTheLevelAndKeepsTheRest() throws {
        let id = try grant()
        let store = try AppAccessStore(directory: fixture.directory)
        try store.set(AppAccess(name: "Marie", rules: CallerRules(level: .chosen, apps: [.init("Notes", opens: true)])), for: id)
        XCTAssertEqual(try AuthCommand.parse(["access", id, "everything"]), .state(.setAccess(grantID: id, level: .everything)))
        _ = try AuthCommand.perform(.setAccess(grantID: id, level: .everything), directory: fixture.directory)
        let access = try AppAccessStore(directory: fixture.directory).access(of: id)
        XCTAssertEqual(access, AppAccess(name: "Marie", rules: CallerRules(level: .everything, apps: [.init("Notes", opens: true)])))
        XCTAssertTrue(try AuthCommand.perform(.listGrants, directory: fixture.directory).contains("may do: everything"))
        XCTAssertThrowsError(try AuthCommand.perform(.setAccess(grantID: "grant-x", level: .lookOnly),
                                                     directory: fixture.directory))
    }

    func testAuthAccessRefusesAnIncompleteOrUnknownLevel() {
        for args in [["access"], ["access", "g"], ["access", "g", "chosen"], ["access", "g", "everything", "x"]] {
            XCTAssertThrowsError(try AuthCommand.parse(args), "\(args)")
        }
    }

    // MARK: - The list the app shows

    func testTheListNamesTheAppTheViewerAndTheOwnersName() throws {
        let id = try grant()
        try fixture.context.access.set(AppAccess(name: "Marie", rules: .chosen), for: id)
        let grants = fixture.context.grants.all()
        let like = try XCTUnwrap(grants.first)
        let viewer = OAuthGrant(
            grantID: "grant-viewer", clientID: OAuthClient.viewerClientID, scope: ["viewer"], resource: like.resource,
            createdAt: like.createdAt, familyExpiresAt: like.familyExpiresAt, refreshHash: "", refreshExpiresAt: like.refreshExpiresAt,
            retiredRefreshHashes: [], lastUsedAt: like.lastUsedAt)
        let apps = ConnectedApp.list(grants: grants + [viewer], clients: fixture.context.clients.all(),
                                     access: fixture.context.access.access(of:))
        XCTAssertEqual(apps.map(\.name).sorted(), [MenuBarText.viewer, "Marie"].sorted())
        let app = try XCTUnwrap(apps.first { !$0.isViewer })
        XCTAssertEqual(app.selfName, "Example App")
        XCTAssertEqual(app.host, "app.example.com")
        XCTAssertEqual(apps.first { $0.isViewer }?.access.rules, .lookOnly, "no entry, so it may only look")
    }
}
