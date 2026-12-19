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
// ABOUTME: A user code is two groups of four letters and nothing else, and no spelling of it hides in the address shown beside it.
// ABOUTME: Also how long one command can wait on a relay: the start and the pairing each have their ten minutes, and no more.

import Foundation
import XCTest
@testable import mirroir_mcp

final class RelayPairingCodeFormTests: XCTestCase {

    private let host = TestRelay.hostname

    private func grant(userCode: String, uri: String? = nil) -> Result<RelayPairingGrant, RelayPairingResponse.GrantError> {
        let body = PairingAnswers.grantBody(deviceCode: "dc-0123456789", userCode: userCode,
                                            uri: uri ?? PairingAnswers.verificationURI)
        return RelayPairingResponse.grant(body: Data(body.utf8), dialledHost: host)
    }

    // MARK: - The address never carries the code

    func testNoSpellingOfTheCodeIsAcceptedInTheAddress() {
        let carriers = [
            "/pair/WDJB-MJHT", "/pair/wdjbmjht", "/pair/WDJB%2DMJHT", "/pair/%57DJB-MJHT", "/pair/W%44JBMJHT",
            "/pair/WDJB/MJHT", "/pair/WDJB_MJHT", "/pair/W.D.J.B.M.J.H.T", "/pair;code=wdjb+mjht", "/W/D/J/B/M/J/H/T",
            "/pair/%2e", "/pair%2Fx",
        ]
        for path in carriers {
            let uri = "https://\(host)\(path)"
            XCTAssertFalse(RelayVerificationURI.check(uri, dialledHost: host, userCode: "WDJB-MJHT"), uri)
            XCTAssertEqual(grant(userCode: "WDJB-MJHT", uri: uri), .failure(.verificationURIRefused), uri)
        }
        for path in ["/pair", "", "/", "/pair/device", "/account/pair-a-mac"] {
            let uri = "https://\(host)\(path)"
            XCTAssertTrue(RelayVerificationURI.check(uri, dialledHost: host, userCode: "WDJB-MJHT"), uri)
        }
    }

    // MARK: - What may be shown after "Type this code"

    func testAUserCodeIsTwoGroupsOfFourLettersOfTheAlphabet() throws {
        let shown = try grant(userCode: "WDJB-MJHT").get()
        XCTAssertEqual(shown.userCode, "WDJB-MJHT")
        XCTAssertEqual(try grant(userCode: try RelayPairingFixtures.pairing(.userCode)).get().userCode,
                       try RelayPairingFixtures.pairing(.userCode))

        let refused = [
            "https://evil.example", "evil.example/pair", "WDJBMJHT", "WDJB MJHT", "WDJB-MJH", "WDJB-MJHTB", "wdjb-mjht",
            "WDJA-MJHT", "WDJ1-MJHT", "WDJB-MJHY", "WDJB--MJHT", "-WDJBMJHT", "WDJB-MJHT ", " WDJB-MJHT", "WDJB\u{2010}MJHT",
            "\u{FF37}DJB-MJHT", "call 555-0100", "",
        ]
        for code in refused {
            XCTAssertEqual(grant(userCode: code), .failure(.malformed), code.debugDescription)
        }
    }

    // MARK: - How long one command waits on a relay

    private func run(_ answers: [RelayPairingExchangeResult], storedWait: TimeInterval? = nil) throws
        -> (scheduler: SteppingScheduler, exchange: ScriptedPairingExchange, startedAt: TimeInterval) {
        let directory = NSTemporaryDirectory() + "relay-code-form-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let wallClock = Date(timeIntervalSince1970: 1_800_000_000)
        let endpoint = try RelayEndpoint("https://\(host)")
        if let storedWait {
            try RelayPairingWaitStore.save(notBefore: wallClock.addingTimeInterval(storedWait), for: endpoint.url,
                                           in: directory)
        }
        let scheduler = SteppingScheduler()
        let exchange = ScriptedPairingExchange(scheduler, answers)
        let startedAt = scheduler.now()
        _ = try? RelayPairer.pair(
            endpoint: endpoint, key: PublicOnlyDeviceKey(publicKey: try RelayPairingFixtures.publicKey()),
            deviceName: "studio",
            dependencies: .init(exchange: exchange, scheduler: scheduler, now: { wallClock }, directory: directory,
                                progress: { _ in }, log: { _, _ in }))
        return (scheduler, exchange, startedAt)
    }

    func testAStoredWaitCountsInTheTenMinutesOfTheStart() throws {
        let refusals = Array(repeating: PairingAnswers.reply(429, retryAfter: "250"), count: 3)
        let (scheduler, exchange, _) = try run(refusals, storedWait: 300)
        XCTAssertEqual(scheduler.delays, [300, 250], "300 s stored, one refusal waited, the next would pass 600 s")
        XCTAssertEqual(exchange.posts.count, 2)
    }

    func testRefusalsThenAPairingNeverApprovedEndWithinTwiceTenMinutes() throws {
        let cap = TimeInterval(RelayPairingWait.retryAfterCap)
        // The most refusals a start waits out, alone and after a stored wait.
        let cases: [(stored: TimeInterval?, refusals: Int)] = [(nil, 58), (120, 46)]
        for (stored, refusals) in cases {
            let answers = Array(repeating: PairingAnswers.reply(429), count: refusals)
                + [try PairingAnswers.fixtureGrant()] + Array(repeating: PairingAnswers.pending, count: 400)
            let (scheduler, exchange, startedAt) = try run(answers, storedWait: stored)
            XCTAssertLessThanOrEqual(scheduler.delays.reduce(0, +), 2 * cap)
            XCTAssertTrue(exchange.posts.contains { $0.path == .token }, "the pairing started")
            let grantAt = try XCTUnwrap(exchange.posts.last { $0.path == .deviceAuthorization }?.at)
            XCTAssertLessThan(grantAt - startedAt, cap, "the code arrives within the start's ten minutes")
            XCTAssertLessThanOrEqual(scheduler.now() - grantAt, cap, "and lives ten minutes from its own arrival")
        }
        // One refusal more and the start stops: no code, and nothing waited past its ten minutes.
        let (scheduler, exchange, _) = try run(Array(repeating: PairingAnswers.reply(429), count: 60))
        XCTAssertLessThan(scheduler.delays.reduce(0, +), cap)
        XCTAssertFalse(exchange.posts.contains { $0.path == .token })
    }
}
