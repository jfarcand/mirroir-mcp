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
// ABOUTME: `mirroir-mcp auth list` and `auth revoke <grant-id>|--all` over real grants: what is shown, what is withdrawn,
// ABOUTME: and that a running server stops accepting the withdrawn grants' tokens.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class AuthGrantCommandTests: XCTestCase {

    private var fixture: OAuthTestServer!

    override func setUpWithError() throws {
        fixture = try OAuthTestServer()
    }

    override func tearDown() {
        fixture = nil
    }

    /// A grant made through the code flow; returns its access token.
    private func grant() throws -> String {
        let response = fixture.exchange(try fixture.code())
        XCTAssertEqual(response.status, 200)
        return try XCTUnwrap(OAuthTestServer.json(response)["access_token"] as? String)
    }

    func testListShowsEachGrant() throws {
        XCTAssertEqual(try AuthCommand.perform(.listGrants, directory: fixture.directory), "No grants.")
        _ = try grant()
        let listing = try AuthCommand.perform(.listGrants, directory: fixture.directory)
        XCTAssertTrue(listing.hasPrefix("grant-"), listing)
        XCTAssertTrue(listing.contains(OAuthTestServer.publicClientID), listing)
        XCTAssertTrue(listing.contains(OAuthTestServer.issuer + "/mcp"), listing)
        XCTAssertTrue(listing.contains("created ") && listing.contains("used ") && listing.contains("ends "), listing)
        XCTAssertFalse(listing.contains("mirroir_rt_"), "no token or hash of one is printed")
    }

    func testRevokingOneGrantLeavesTheOthers() throws {
        let first = try grant()
        let second = try grant()
        let ids = fixture.context.grants.all().map(\.grantID)
        XCTAssertEqual(ids.count, 2)
        XCTAssertTrue(try AuthCommand.perform(.revoke(grantID: ids[0]), directory: fixture.directory).contains(ids[0]))
        fixture.clock.advance(TimeInterval(TimingConstants.oauthStateReloadIntervalSeconds))
        let verdicts = [first, second].map { fixture.server.verify(bearer: $0, for: fixture.mcp.identifier) }
        XCTAssertEqual(verdicts.filter { $0 == .invalid }.count, 1, "the running server drops the revoked grant")
        XCTAssertThrowsError(try AuthCommand.perform(.revoke(grantID: ids[0]), directory: fixture.directory)) {
            XCTAssertEqual($0 as? AuthCommand.Failure, .noSuchGrant(ids[0]))
        }
    }

    func testRevokeAllWithdrawsEveryGrant() throws {
        let tokens = [try grant(), try grant()]
        XCTAssertTrue(try AuthCommand.perform(.revoke(grantID: nil), directory: fixture.directory)
            .hasPrefix("Revoked 2 grants"))
        fixture.clock.advance(TimeInterval(TimingConstants.oauthStateReloadIntervalSeconds))
        for token in tokens {
            XCTAssertEqual(fixture.server.verify(bearer: token, for: fixture.mcp.identifier), .invalid)
        }
        XCTAssertEqual(try AuthCommand.perform(.revoke(grantID: nil), directory: fixture.directory),
                       "No grants to revoke.")
    }
}
