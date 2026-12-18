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
// ABOUTME: Tests for the relay terminal app's snapshot parts: the rail, This Mac's checks, the tunnel and certificate
// ABOUTME: rows, the waiting requests, and the grants joined with their clients (built-in clients never listed).

import XCTest
@testable import mirroir_mcp

final class RelayConsoleStateTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_797_595_200)

    func testTheRailMarksTheStepsBeforeAndAfter() {
        XCTAssertEqual(RelayConsoleState.rail(current: .confirm).map(\.status), [.done, .current, .todo, .todo, .todo])
        XCTAssertEqual(RelayConsoleState.rail(current: .connect).map(\.status), [.done, .done, .done, .done, .current])
        XCTAssertEqual(RelayConsoleState.rail(current: .checks).map(\.label), RelayConsoleText.railLabels)
        XCTAssertEqual(RelayConsoleState.rail(current: .panel), [])
    }

    func testADoctorWarningIsAFactNotAFailure() {
        let warned = DoctorCheck(name: "n", status: .warned, detail: "d", fixHint: "h", fixURL: "u")
        XCTAssertEqual(RelayConsoleState.check(warned), .init(name: "n", status: .info, detail: "d", fixHint: "h",
                                                             fixURL: "u"))
        XCTAssertEqual(RelayConsoleState.check(.init(name: "n", status: .failed, detail: "d", fixHint: nil)).status, .fail)
        XCTAssertEqual(RelayConsoleState.check(.init(name: "n", status: .passed, detail: "d", fixHint: nil)).status, .ok)
    }

    func testThisMacFailsWithoutASecureEnclaveOrFromTheNpxCache() {
        let macOS = DoctorCheck(name: "macOS version", status: .passed, detail: "macOS 27.2.1", fixHint: nil)
        let good = RelayConsoleState.macChecks(.init(version: "0.56.0", macOS: macOS, canCreateKeys: true,
                                                     channel: .homebrew, enrolledHostname: nil))
        XCTAssertFalse(good.contains { $0.status == .fail })
        XCTAssertEqual(good.last, .init(name: RelayConsoleText.relayCheck, status: .info,
                                        detail: RelayConsoleText.relayNotPaired))
        let bad = RelayConsoleState.macChecks(.init(version: "0.56.0", macOS: macOS, canCreateKeys: false,
                                                    channel: .npx, enrolledHostname: "h.relay.mirroir.dev"))
        XCTAssertEqual(bad.filter { $0.status == .fail }.map(\.name),
                       [RelayConsoleText.deviceKeyCheck, RelayConsoleText.installCheck])
        XCTAssertEqual(bad.last?.detail, RelayConsoleText.relayPaired(host: "h.relay.mirroir.dev"))
    }

    func testTheTunnelRow() {
        func state(_ phase: RelayTunnelState.Phase) -> RelayTunnelState {
            RelayTunnelState(phase: phase, detail: "relay: \(phase.rawValue)", at: now, pid: 1)
        }
        let host = "relay.mirroir.dev"
        XCTAssertEqual(RelayConsoleState.tunnelRow(nil, relayHost: host, writerIsAlive: false),
                       .init(status: .wait, detail: RelayConsoleText.tunnelNoReport))
        XCTAssertEqual(RelayConsoleState.tunnelRow(state(.up), relayHost: host, writerIsAlive: true),
                       .init(status: .ok, detail: RelayConsoleText.tunnelOnline, note: host))
        XCTAssertEqual(RelayConsoleState.tunnelRow(state(.up), relayHost: host, writerIsAlive: false).status, .fail)
        XCTAssertEqual(RelayConsoleState.tunnelRow(state(.connecting), relayHost: host, writerIsAlive: true).status, .wait)
        XCTAssertEqual(RelayConsoleState.tunnelRow(state(.waiting), relayHost: host, writerIsAlive: true),
                       .init(status: .fail, detail: "relay: waiting"))
    }

    func testTheCertificateRow() {
        let managed = ACMEState(directory: "https://acme.example/dir", hostname: "h",
                                nextRenewal: now.addingTimeInterval(86_400 * 61))
        let valid = RelayCertificateReport.Facts(certificate: .valid(notAfter: now.addingTimeInterval(86_400 * 80)),
                                                 state: managed)
        XCTAssertEqual(RelayConsoleState.certificateRow(valid, now: now),
                       .init(status: .ok, detail: RelayConsoleText.certificateValid,
                             note: RelayConsoleText.renewsIn(days: 61)))
        let byHand = RelayCertificateReport.Facts(certificate: .valid(notAfter: now.addingTimeInterval(86_400 * 80)),
                                                  state: nil)
        XCTAssertEqual(RelayConsoleState.certificateRow(byHand, now: now).note, RelayConsoleText.expiresIn(days: 80))
        XCTAssertEqual(RelayConsoleState.certificateRow(.init(certificate: .absent, state: managed), now: now),
                       .init(status: .wait, detail: RelayConsoleText.certificateObtaining))
        XCTAssertEqual(RelayConsoleState.certificateRow(.init(certificate: .absent, state: nil), now: now).status, .fail)
        var failing = managed
        failing.lastError = "rate limited"
        failing.lastErrorAt = now
        XCTAssertEqual(RelayConsoleState.certificateRow(.init(certificate: .absent, state: failing), now: now).note,
                       "rate limited")
        XCTAssertEqual(RelayConsoleState.certificateRow(.init(certificate: .expired(now), state: nil), now: now).status,
                       .fail)
    }

    func testPendingRequestsKeepTheirOrderAndCode() throws {
        let rows = RelayConsoleState.pending([
            try ConsoleHarness.request("Claude", code: "K7QF-3WNA", redirect: "https://claude.ai/cb"),
            try ConsoleHarness.request("ChatGPT", code: "P2XM-8RDC", redirect: "https://chatgpt.com/cb"),
        ])
        XCTAssertEqual(rows, [.init(client: "Claude", host: "claude.ai", ageS: 3, code: "K7QF-3WNA",
                                    address: "203.0.113.7"),
                              .init(client: "ChatGPT", host: "chatgpt.com", ageS: 3, code: "P2XM-8RDC",
                                    address: "203.0.113.7")])
    }

    func testGrantsAreJoinedWithTheirClientsOldestFirstWithoutBuiltInClients() {
        func client(_ id: String, _ name: String, _ registration: OAuthClient.Registration,
                    redirect: String) -> OAuthClient {
            OAuthClient(clientID: id, name: name, registration: registration, authMethod: .none, secretHash: nil,
                        grantTypes: [.authorizationCode], redirectURIs: [redirect], createdAt: now)
        }
        func grant(_ id: String, client: String, daysAgo: Double) -> OAuthGrant {
            let created = now.addingTimeInterval(-86_400 * daysAgo)
            return OAuthGrant(grantID: id, clientID: client, scope: ["mcp"], resource: "https://h/mcp",
                              createdAt: created, familyExpiresAt: now.addingTimeInterval(86_400),
                              refreshHash: "r", refreshExpiresAt: now.addingTimeInterval(43_200),
                              retiredRefreshHashes: [], lastUsedAt: created.addingTimeInterval(86_400))
        }
        let clients = [client("c1", "Claude", .dynamic, redirect: "https://claude.ai/api/callback"),
                       client("c2", "ChatGPT", .metadataDocument, redirect: "https://chatgpt.com/cb"),
                       client("viewer", "Viewer", .builtIn, redirect: "https://h/viewer")]
        let grants = [grant("g2", client: "c2", daysAgo: 2), grant("g1", client: "c1", daysAgo: 15),
                      grant("g3", client: "viewer", daysAgo: 1), grant("g4", client: "gone", daysAgo: 1)]
        let utc = TimeZone(identifier: "UTC") ?? .current
        XCTAssertEqual(RelayConsoleState.allowed(grants: grants, clients: clients, timeZone: utc), [
            .init(id: "g1", client: "Claude", host: "claude.ai", since: "Dec 3",
                  created: "Dec 3, 12:00", renewed: "Dec 4, 12:00", ends: "Dec 19, 00:00"),
            .init(id: "g2", client: "ChatGPT", host: "chatgpt.com", since: "Dec 16",
                  created: "Dec 16, 12:00", renewed: "Dec 17, 12:00", ends: "Dec 19, 00:00"),
        ])
    }
}
