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
// ABOUTME: A whole pairing against a scripted exchange: the start request and its refusals, what a person is shown, and every way out.
// ABOUTME: Time is a clock that steps by each wait, so a pairing of ten minutes runs at once and its waits can be read.

import Foundation
import XCTest
@testable import mirroir_mcp

final class RelayPairerTests: XCTestCase {

    private var directory = ""
    private let scheduler = SteppingScheduler()
    private let transcript = PairingTranscript()
    private let wallClock = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        directory = NSTemporaryDirectory() + "relay-pairer-\(UUID().uuidString)"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: directory)
    }

    private func endpoint() throws -> RelayEndpoint { try RelayEndpoint("https://\(TestRelay.hostname)") }

    private func pair(_ exchange: ScriptedPairingExchange) throws -> RelayPairingApproval {
        try RelayPairer.pair(
            endpoint: try endpoint(), key: PublicOnlyDeviceKey(publicKey: try RelayPairingFixtures.publicKey()),
            deviceName: "studio",
            dependencies: .init(exchange: exchange, scheduler: scheduler, now: { [wallClock] in wallClock },
                                directory: directory, progress: transcript.progress, log: transcript.log))
    }

    private func failure(_ answers: [RelayPairingExchangeResult], file: StaticString = #filePath,
                         line: UInt = #line) -> (RelayPairer.Failure?, ScriptedPairingExchange) {
        let exchange = ScriptedPairingExchange(scheduler, answers)
        do {
            _ = try pair(exchange)
            XCTFail("the pairing did not fail", file: file, line: line)
            return (nil, exchange)
        } catch {
            return (error as? RelayPairer.Failure, exchange)
        }
    }

    func testAPairingPollsUntilItIsApproved() throws {
        let exchange = ScriptedPairingExchange(scheduler, [
            try PairingAnswers.fixtureGrant(), PairingAnswers.pending, PairingAnswers.slowDown, PairingAnswers.pending,
            .failed("down"), PairingAnswers.reply(503), try PairingAnswers.fixtureApproval(),
        ])
        let approval = try pair(exchange)
        XCTAssertEqual(approval.accountName, "octocat")
        XCTAssertEqual(scheduler.delays, [5, 5, 10, 10, 20, 20])
        XCTAssertEqual(exchange.closeCount, 1)
        XCTAssertEqual(transcript.shown.count, 3, "the instructions, the failed poll and the refusal")
        XCTAssertEqual(transcript.shown[1], "The relay could not be reached. Next try in 20 s. The code above is still good.")
        XCTAssertEqual(transcript.shown[2], "The relay cannot answer for the moment. Next try in 20 s. "
            + "The code above is still good: do not type it again.")
        XCTAssertEqual(transcript.logged, [
            "pairing: start request to \(TestRelay.hostname)",
            "pairing: code received, good for 600 s, interval 5 s",
            "pairing poll: HTTP 400, code authorization_pending, new connection",
            "pairing poll: slow_down, interval now 10 s",
            "pairing poll: HTTP 400, code authorization_pending, new connection",
            "pairing poll failed: no answer; next request in 20 s",
            "pairing poll refused: HTTP 503, Retry-After none, code none; next request in 20 s",
            "pairing approved at the relay; asking for the confirmation here",
        ])
        XCTAssertEqual(transcript.verbose.count, 2, "only the pending polls are verbose")
    }

    func testTheStartRequestWaitsOutARefusalAndSendsAgain() throws {
        let exchange = ScriptedPairingExchange(scheduler, [
            PairingAnswers.reply(429, retryAfter: "60", body: #"{"error":"rate_limited"}"#), PairingAnswers.reply(503),
            try PairingAnswers.fixtureGrant(), try PairingAnswers.fixtureApproval(),
        ])
        _ = try pair(exchange)
        XCTAssertEqual(scheduler.delays, [60, 10, 5])
        XCTAssertEqual(Array(transcript.shown.prefix(2)), [
            "The relay is limiting requests. There is no code yet. Next try in 60 s.",
            "The relay cannot answer for the moment. There is no code yet. Next try in 10 s.",
        ])
        XCTAssertNil(RelayPairingWaitStore.notBefore(for: try endpoint().url, in: directory),
                     "a pairing that started clears the stored wait")
    }

    func testAWaitThatPassesTenMinutesStopsAtOnce() throws {
        let (failed, exchange) = failure([PairingAnswers.reply(429, retryAfter: "86400")])
        XCTAssertEqual(failed, .startOutlasted(status: 429, notBefore: wallClock.addingTimeInterval(600)))
        XCTAssertEqual(exchange.posts.count, 1)
        XCTAssertTrue(scheduler.delays.isEmpty)
        XCTAssertTrue(transcript.shown.isEmpty)
        let after = RelayPairingText.clock(wallClock.addingTimeInterval(600))
        XCTAssertEqual(failed?.localizedDescription,
                       "The relay is limiting requests and asks this Mac to wait. Run the command again after \(after).")
        XCTAssertEqual(RelayPairer.Failure.startOutlasted(status: 503, notBefore: wallClock).localizedDescription,
                       "The relay cannot answer for the moment. Run the command again after \(RelayPairingText.clock(wallClock)).")

        // Waits that fit one by one stop once their sum would pass the ten minutes.
        RelayPairingWaitStore.clear(in: directory)
        let many = Array(repeating: PairingAnswers.reply(429, retryAfter: "250"), count: 3)
        let later = SteppingScheduler()
        let exchangeOfMany = ScriptedPairingExchange(later, many)
        XCTAssertThrowsError(try RelayPairer.pair(
            endpoint: try endpoint(), key: PublicOnlyDeviceKey(publicKey: try RelayPairingFixtures.publicKey()),
            deviceName: "studio",
            dependencies: .init(exchange: exchangeOfMany, scheduler: later, now: { [wallClock] in wallClock },
                                directory: directory, progress: { _ in }, log: { _, _ in }))) {
            XCTAssertEqual($0 as? RelayPairer.Failure, .startOutlasted(status: 429, notBefore: wallClock.addingTimeInterval(250)))
        }
        XCTAssertEqual(later.delays, [250, 250])
        XCTAssertEqual(exchangeOfMany.posts.count, 3)
    }

    func testAWaitPastTheLifetimeTellsThePersonAtOnce() throws {
        let (failed, exchange) = failure([
            try PairingAnswers.fixtureGrant(), PairingAnswers.pending,
            PairingAnswers.reply(429, retryAfter: "999999999999999999999999999999", body: #"{"error":"rate_limited"}"#),
        ])
        XCTAssertEqual(failed, .ended(.expired, host: TestRelay.hostname))
        XCTAssertEqual(exchange.posts.count, 3, "no request follows the refusal")
        XCTAssertEqual(scheduler.delays, [5, 5, 590], "the pairing is kept to its deadline")
        let after = RelayPairingText.clock(wallClock.addingTimeInterval(600))
        XCTAssertEqual(transcript.shown.last, "The relay is limiting requests. It asks this Mac to wait 600 s, longer "
            + "than the code lasts. Do not type the code: this Mac can no longer use it. This command ends in 590 s; "
            + "run it again after \(after).")
        XCTAssertEqual(Array(transcript.logged.suffix(2)), [
            "pairing poll refused: HTTP 429, Retry-After above 600 s (counted as 600), code rate_limited; "
                + "next request in 600 s",
            "pairing: the wait of 600 s passes the code's lifetime; no request follows",
        ])
        XCTAssertEqual(RelayPairingWaitStore.notBefore(for: try endpoint().url, in: directory),
                       wallClock.addingTimeInterval(600))
        XCTAssertEqual(failed?.localizedDescription,
                       "The code was not approved in time. Do not type it any more. Run the command again for a new one.")
    }

    func testASecondRunInsideTheWaitSendsNothingBeforeItEnds() throws {
        try RelayPairingWaitStore.save(notBefore: wallClock.addingTimeInterval(42.5), for: try endpoint().url,
                                       in: directory)
        let exchange = ScriptedPairingExchange(scheduler, [try PairingAnswers.fixtureGrant(),
                                                           try PairingAnswers.fixtureApproval()])
        let before = scheduler.now()
        _ = try pair(exchange)
        XCTAssertEqual(scheduler.delays.first, 43)
        XCTAssertEqual(exchange.posts[0].at - before, 43, "the first request leaves after the stored wait")
        XCTAssertEqual(transcript.shown.first, "The relay asked this Mac to wait. Next try in 43 s.")
    }

    func testAStoredWaitOfAnotherRelayOrOfThePastOrTooFarAheadIsBounded() throws {
        try RelayPairingWaitStore.save(notBefore: wallClock.addingTimeInterval(300), for: "https://other.example",
                                       in: directory)
        XCTAssertNil(RelayPairingWaitStore.notBefore(for: try endpoint().url, in: directory))
        try RelayPairingWaitStore.save(notBefore: wallClock.addingTimeInterval(-5), for: try endpoint().url,
                                       in: directory)
        _ = try pair(ScriptedPairingExchange(scheduler, [try PairingAnswers.fixtureGrant(),
                                                         try PairingAnswers.fixtureApproval()]))
        XCTAssertEqual(scheduler.delays, [5], "a time that has passed is not waited for")

        try RelayPairingWaitStore.save(notBefore: wallClock.addingTimeInterval(90_000), for: try endpoint().url,
                                       in: directory)
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(
            atPath: RelayPairingWaitStore.path(in: directory))[.posixPermissions] as? NSNumber)
        XCTAssertEqual(mode.uint16Value, 0o600)
        _ = try pair(ScriptedPairingExchange(scheduler, [try PairingAnswers.fixtureGrant(),
                                                         try PairingAnswers.fixtureApproval()]))
        XCTAssertEqual(scheduler.delays, [5, 600, 5], "a stored time further ahead than any wait counts as the longest wait")
    }

    func testA404SaysTheRelayHasNoAccounts() {
        let (failed, exchange) = failure([PairingAnswers.reply(404, body: "<html>Not Found</html>")])
        XCTAssertEqual(failed, .relayHasNoAccounts)
        XCTAssertEqual(exchange.posts.count, 1)
        XCTAssertEqual(failed?.localizedDescription, "This relay has no accounts, so it cannot pair. Enrol with a "
            + "one-time token from its operator: --token-stdin, --token <token> or MIRROIR_RELAY_TOKEN.")
    }

    func testAnyOtherStatusAtTheStartStopsAndIsNotSentAgain() {
        let stops: [(Int, String, RelayPairingErrorCode, String)] = [
            (400, #"{"error":"invalid_request"}"#, .invalidRequest, "HTTP 400 (invalid_request)"),
            (400, #"{"error":"invalid_client"}"#, .invalidClient, "HTTP 400 (invalid_client)"),
            (403, "", .none, "HTTP 403"), (500, "oops", .none, "HTTP 500"),
            (421, #"{"error":"made_up"}"#, .other, "HTTP 421"), (307, "", .none, "HTTP 307"),
        ]
        for (status, body, code, shown) in stops {
            let (failed, exchange) = failure([PairingAnswers.reply(status, body: body)])
            XCTAssertEqual(failed, .startStopped(status: status, code: code))
            XCTAssertEqual(exchange.posts.count, 1, "HTTP \(status) is not sent again")
            XCTAssertEqual(failed?.localizedDescription, "The pairing could not start: the relay answered \(shown).")
        }
        XCTAssertTrue(scheduler.delays.isEmpty)
        XCTAssertEqual(failure([PairingAnswers.reply(200, body: "{}")]).0, .startUnreadable)
        XCTAssertEqual(failure([.failed("offline")]).0, .unreachable("offline"))
        XCTAssertEqual(failure([.certificateInvalid("expired")]).0, .certificateInvalid("expired"))
    }

    func testNothingIsShownWhenTheVerificationURIIsRefused() throws {
        let body = PairingAnswers.grantBody(deviceCode: try RelayPairingFixtures.pairing(.deviceCode),
                                            userCode: try RelayPairingFixtures.pairing(.userCode),
                                            uri: "https://evil.example/pair")
        let (failed, exchange) = failure([PairingAnswers.reply(200, body: body)])
        XCTAssertEqual(failed, .verificationURIRefused(host: TestRelay.hostname))
        XCTAssertTrue(transcript.shown.isEmpty, "neither the code nor the address is shown")
        XCTAssertEqual(exchange.posts.count, 1, "no poll is sent")
        XCTAssertEqual(failed?.localizedDescription,
                       "The relay named a sign-in page that is not on \(TestRelay.hostname). Nothing was paired.")
        XCTAssertFalse(transcript.logged.joined().contains("evil.example"))
    }

    func testEveryEndOfAPairingHasItsSentence() throws {
        let ends: [(RelayPairingExchangeResult, RelayPairingSession.Outcome, String)] = [
            (PairingAnswers.reply(400, body: #"{"error":"access_denied"}"#), .denied,
             "The pairing was denied in the browser. Nothing was enrolled."),
            (PairingAnswers.reply(400, body: #"{"error":"expired_token"}"#), .expired,
             "The code was not approved in time. Do not type it any more. Run the command again for a new one."),
            (PairingAnswers.reply(400, body: #"{"error":"invalid_grant"}"#), .unknownPairing,
             "The relay no longer knows this pairing (HTTP 400, invalid_grant). Run the command again."),
            (PairingAnswers.reply(500), .stopped(status: 500, code: .none),
             "The pairing failed: the relay answered HTTP 500."),
            (PairingAnswers.reply(403, body: #"{"error":"invalid_request"}"#), .stopped(status: 403, code: .invalidRequest),
             "The pairing failed: the relay answered HTTP 403 (invalid_request)."),
            (PairingAnswers.reply(200, body: "[]"), .unreadableApproval,
             "The pairing failed: the relay's answer could not be read."),
            (try PairingAnswers.fixtureApproval(host: "evil.example"), .relayNamedAnotherHost,
             "The relay answered for another name than \(TestRelay.hostname). Nothing was enrolled."),
            (.certificateInvalid("expired"), .certificateInvalid("expired"),
             "The relay's certificate did not validate (expired). Nothing more was sent."),
        ]
        for (answer, outcome, sentence) in ends {
            let (failed, exchange) = failure([try PairingAnswers.fixtureGrant(), answer])
            XCTAssertEqual(failed, .ended(outcome, host: TestRelay.hostname))
            XCTAssertEqual(failed?.localizedDescription, sentence)
            XCTAssertEqual(exchange.posts.count, 2, "\(outcome): nothing is sent after the end")
        }
    }

    func testTheExchangerIsClosedOnEveryWayOut() throws {
        let scripts: [[RelayPairingExchangeResult]] = [
            [.failed("offline")], [.certificateInvalid("expired")], [PairingAnswers.reply(404)],
            [PairingAnswers.reply(429, retryAfter: "601")], [PairingAnswers.reply(200, body: "{}")],
            [try PairingAnswers.fixtureGrant(), PairingAnswers.reply(500)],
            [try PairingAnswers.fixtureGrant(expiresIn: 4)],
        ]
        for script in scripts {
            let (_, exchange) = failure(script)
            XCTAssertEqual(exchange.closeCount, 1, "\(script.count) answers")
            XCTAssertEqual(exchange.unusedAnswers, 0)
        }
        let approved = ScriptedPairingExchange(scheduler, [try PairingAnswers.fixtureGrant(),
                                                           try PairingAnswers.fixtureApproval()])
        _ = try pair(approved)
        XCTAssertEqual(approved.closeCount, 1)
    }

    func testDurationsAndTheClockReadAsAPersonExpects() {
        XCTAssertEqual([600, 60, 90, 45, 120].map(RelayPairingText.duration),
                       ["10 minutes", "1 minute", "90 s", "45 s", "2 minutes"])
        let utc = try? XCTUnwrap(TimeZone(identifier: "UTC"))
        XCTAssertEqual(utc.map { RelayPairingText.clock(Date(timeIntervalSince1970: 1_800_000_000), timeZone: $0) },
                       "08:00")
    }
}
