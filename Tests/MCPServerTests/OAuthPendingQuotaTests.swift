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
// ABOUTME: The pending-registration quota per registrant address: other addresses' floods never push out a waiting client,
// ABOUTME: an address past its share forgets its own oldest, a full total refuses with an honest Retry-After, approval ends pending.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class OAuthPendingQuotaTests: XCTestCase {

    private var fixture: OAuthTestServer!

    override func setUpWithError() throws {
        fixture = try OAuthTestServer()
    }

    override func tearDown() {
        fixture = nil
    }

    private static let owner = PeerAddress(host: "198.51.100.10")
    private static let strangers = [PeerAddress(host: "192.0.2.20"), PeerAddress(host: "192.0.2.21"),
                                    PeerAddress(host: "2001:db8:7::1")]
    private static let perAddress = TimingConstants.oauthMaxPendingRegistrationsPerAddress

    /// POST a public-client registration from `peer`.
    private func register(from peer: PeerAddress) throws -> HTTPResponse {
        let body = try JSONSerialization.data(withJSONObject: [
            "redirect_uris": [OAuthTestServer.redirectURI], "token_endpoint_auth_method": "none"])
        return fixture.server.respond(
            to: HTTPRequest(method: "POST", path: OAuthMetadata.registerPath,
                            headers: ["content-type": "application/json"], body: body),
            peer: peer)
    }

    /// Register from `peer` and return the new client's id.
    private func registered(from peer: PeerAddress) throws -> String {
        let response = try register(from: peer)
        XCTAssertEqual(response.status, 201, String(decoding: response.body, as: UTF8.self))
        return try XCTUnwrap(OAuthTestServer.json(response)["client_id"] as? String)
    }

    private func isKnown(_ id: String) -> Bool {
        fixture.context.clients.client(id: id) != nil
    }

    // MARK: - Groups

    func testAFloodFromOtherAddressesNeverPushesOutAWaitingClient() throws {
        let waiting = try registered(from: Self.owner)
        for stranger in Self.strangers {
            for _ in 0...Self.perAddress {
                _ = try registered(from: stranger)
                fixture.clock.advance(1)
            }
        }
        XCTAssertTrue(isKnown(waiting), "another address's registrations never forget this one")
        XCTAssertTrue(try XCTUnwrap(fixture.context.clients.client(id: waiting)).isPending)

        let code = try fixture.code(["client_id": waiting])
        let exchanged = fixture.exchange(code, ["client_id": waiting])
        XCTAssertEqual(exchanged.status, 200, String(decoding: exchanged.body, as: UTF8.self))
        XCTAssertNotNil(try OAuthTestServer.json(exchanged)["access_token"] as? String)
    }

    func testAnAddressRefillingItsShareForgetsOnlyItsOwnOldest() throws {
        let other = try registered(from: Self.strangers[0])
        var own: [String] = []
        for _ in 0..<Self.perAddress {
            own.append(try registered(from: Self.owner))
            fixture.clock.advance(1)
        }
        let next = try registered(from: Self.owner)
        XCTAssertFalse(isKnown(own[0]), "the address's own oldest made room")
        XCTAssertTrue(own.dropFirst().allSatisfy(isKnown))
        XCTAssertTrue(isKnown(next))
        XCTAssertTrue(isKnown(other), "another address's waiting client is kept")
    }

    func testAnIPv6SlashSixtyFourIsOneAddress() throws {
        var first: [String] = []
        for index in 0..<Self.perAddress {
            first.append(try registered(from: PeerAddress(host: "2001:db8:1:2::\(index + 1)")))
            fixture.clock.advance(1)
        }
        _ = try registered(from: PeerAddress(host: "2001:db8:1:2:ffff:ffff:ffff:ffff"))
        XCTAssertFalse(isKnown(first[0]), "one /64 shares one share of the quota")
        XCTAssertTrue(first.dropFirst().allSatisfy(isKnown))
    }

    // MARK: - Approval

    func testApprovalOnTheConsentPageEndsPending() throws {
        let id = try registered(from: Self.owner)
        let approved = fixture.approve(["client_id": id])
        XCTAssertEqual(approved.status, 303)
        XCTAssertNotNil(try OAuthTestServer.redirectParameters(approved)["code"])
        let client = try XCTUnwrap(fixture.context.clients.client(id: id))
        XCTAssertFalse(client.isPending, "the owner's approval, not the code exchange, ends pending")
        XCTAssertNotNil(client.authorizedAt)

        for _ in 0...Self.perAddress { _ = try registered(from: Self.owner) }
        XCTAssertTrue(isKnown(id), "an approved client is never forgotten for room, even by its own address")
    }

    func testADeniedRequestLeavesTheClientPending() throws {
        let id = try registered(from: Self.owner)
        XCTAssertEqual(fixture.approve(["client_id": id], action: OAuthPages.denyAction).status, 303)
        XCTAssertTrue(try XCTUnwrap(fixture.context.clients.client(id: id)).isPending)
    }

    // MARK: - The total

    /// Fill the total with waiting clients from groups no test peer is in,
    /// one second apart; returns the time the first was registered.
    private func fillTheTotal() throws -> Date {
        let start = fixture.clock.now
        for index in 0..<TimingConstants.oauthMaxPendingRegistrationsTotal {
            let client = OAuthClient(
                clientID: "mirroir-dcr-filler-\(index)", name: "Filler", registration: .dynamic, authMethod: .none,
                secretHash: nil, grantTypes: [.authorizationCode, .refreshToken],
                redirectURIs: [OAuthTestServer.redirectURI], createdAt: fixture.clock.now, expiresAt: fixture.clock.now + fixture.context.clients.inactivityLifetime,
                registrantGroup: "203.0.113.\(index / Self.perAddress)")
            try fixture.context.clients.add(client, pendingQuota: .standard)
            fixture.clock.advance(1)
        }
        return start
    }

    func testAFullTotalRefusesANewAddressWithAnHonestRetryAfter() throws {
        let start = try fillTheTotal()
        let refused = try register(from: Self.owner)
        XCTAssertEqual(refused.status, 429)
        let lifetime = TimeInterval(TimingConstants.oauthPendingRegistrationLifetimeSeconds)
        let expected = Int((start + lifetime).timeIntervalSince(fixture.clock.now).rounded(.up))
        XCTAssertEqual(refused.headers["Retry-After"], String(expected), "the oldest waiting client expires then")
        XCTAssertTrue(isKnown("mirroir-dcr-filler-0"), "nothing was forgotten for the refused registration")
        XCTAssertEqual(fixture.context.clients.all().filter(\.isPending).count,
                       TimingConstants.oauthMaxPendingRegistrationsTotal)

        fixture.clock.advance(TimeInterval(expected))
        XCTAssertFalse(isKnown("mirroir-dcr-filler-0"))
        XCTAssertEqual(try register(from: Self.owner).status, 201, "the expired registration's room is free")
    }

    func testAFullTotalLetsAnAddressReplaceItsOwnWaitingClient() throws {
        _ = try fillTheTotal()
        let filler = "mirroir-dcr-filler-0"
        let group = try XCTUnwrap(fixture.context.clients.client(id: filler)?.registrantGroup)
        XCTAssertEqual(try register(from: PeerAddress(host: group)).status, 201)
        XCTAssertFalse(isKnown(filler), "the address's own oldest made room")
        XCTAssertTrue(isKnown("mirroir-dcr-filler-\(Self.perAddress)"), "the next address's oldest is kept")
    }
}
