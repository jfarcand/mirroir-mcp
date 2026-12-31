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
// ABOUTME: Tests for what the relay offers: reading its plans.json, the first window it leads to, and each plan's words.
// ABOUTME: The network is a double; every answer the app cannot use must lead to the invitation, as with no plan on sale.

import Foundation
import XCTest
@testable import mirroir_mcp

final class RelayOfferTests: XCTestCase {

    /// The plans as the relay lists them once they are on sale.
    static let onSale = """
        {"sign_up": "open", "plans": [
          {"name": "free", "session_hours": 5, "session_minutes": 30, "week_hours": 168, "week_minutes": 180},
          {"name": "pro", "session_hours": 5, "session_minutes": 150, "week_hours": 168, "week_minutes": 900,
           "month": {"amount": 1000, "currency": "usd"}},
          {"name": "ultra", "session_hours": 5, "session_minutes": 3600, "week_hours": 168, "week_minutes": 3600,
           "month": {"amount": 2500, "currency": "usd"}}]}
        """

    /// Gives one answer, and keeps what it was asked.
    private final class Transport: RemoteTransport, @unchecked Sendable {
        // @unchecked Sendable: used from one test's thread.
        let answer: Result<RemoteReply, RemoteTargetError>
        private(set) var asked: [RemoteRequest] = []
        init(_ answer: Result<RemoteReply, RemoteTargetError>) { self.answer = answer }
        func send(_ remote: RemoteRequest, timeoutSeconds: Double) -> Result<RemoteReply, RemoteTargetError> {
            asked.append(remote)
            return answer
        }
    }

    private func reply(_ status: Int, _ body: String) -> Transport {
        Transport(.success(RemoteReply(status: status, body: Data(body.utf8))))
    }

    private func read(_ text: String) -> RelayOffer? { RelayOffer.read(Data(text.utf8)) }

    func testTheRelayIsAskedForItsPlansWithNothingAboutThisMac() throws {
        let transport = reply(200, Self.onSale)
        let offer = try XCTUnwrap(RelayOfferClient.offer(relayURL: "https://relay.example", transport: transport))
        XCTAssertEqual(offer.plans.map(\.name), ["free", "pro", "ultra"])
        XCTAssertEqual(offer.plans.map(\.month?.amount), [nil, 1000, 2500])
        XCTAssertEqual(offer.firstStep, .plans)
        XCTAssertEqual(transport.asked, [RemoteRequest(
            method: "GET", url: try XCTUnwrap(URL(string: "https://relay.example/plans.json")),
            headers: ["Accept": "application/json"])])
    }

    func testAnswersThatAreNotAnOfferAreNone() {
        let long = Self.onSale + String(repeating: " ", count: RelayOfferClient.maxBytes)
        for transport in [reply(404, Self.onSale), reply(302, ""), reply(503, ""), reply(200, "<html>"), reply(200, long),
                          Transport(.failure(.call("no answer")))] {
            XCTAssertNil(RelayOfferClient.offer(relayURL: "https://relay.example", transport: transport))
        }
        XCTAssertNil(RelayOfferClient.offer(relayURL: "not a relay", transport: reply(200, Self.onSale)))
    }

    func testTheFirstWindowFollowsWhoMaySignUpAndWhetherPlansAreOnSale() throws {
        let invited = try XCTUnwrap(read(Self.onSale.replacingOccurrences(of: "open", with: "invitation")))
        XCTAssertEqual([invited.firstStep, invited.afterInvitation], [.invitation, .plans])
        let today = try XCTUnwrap(read(#"{"sign_up": "invitation", "plans": []}"#))
        XCTAssertEqual([today.firstStep, today.afterInvitation], [.invitation, .pair])
        XCTAssertEqual(try XCTUnwrap(read(#"{"sign_up": "open", "plans": []}"#)).firstStep, .pair)
        XCTAssertEqual([RelayOffer.unknown.firstStep, RelayOffer.unknown.afterInvitation], [.invitation, .pair])
    }

    func testAListTheWindowCannotShowWholeIsNotShownInPart() {
        let changes = [("\"open\"", "\"closed\""), ("\"session_minutes\": 150", "\"session_minutes\": 0"),
                       ("\"amount\": 1000", "\"amount\": -1"), ("\"amount\": 1000", "\"amount\": \"ten\""),
                       ("\"usd\"", "\"dollars\""), ("\"pro\"", "\"pro plan\""), ("\"pro\"", "\"\""),
                       ("\"week_minutes\": 180", "\"week_minutes\": 180, \"month\": {\"amount\": 1, \"currency\": \"usd\"}")]
        for (old, new) in changes {
            let text = Self.onSale.replacingOccurrences(of: old, with: new)
            XCTAssertNotEqual(text, Self.onSale)
            XCTAssertNil(read(text), "\(old) -> \(new)")
        }
    }

    func testEachPlanSaysItsPriceAndItsTime() throws {
        let plans = try XCTUnwrap(read(Self.onSale)).plans
        XCTAssertEqual(plans.map { RelayPlanText.price($0, among: plans) }, ["$0", "$10", "$25"])
        XCTAssertEqual(plans.map { RelayPlanText.comparison($0, with: plans[0]) },
                       ["The base amount of time", "5 times the time of Free", "20 times the time of Free"])
        XCTAssertEqual(plans.map(RelayPlanText.limits), [
            "About 30 minutes every 5 hours, 3 hours a week.", "About 2.5 hours every 5 hours, 15 hours a week.",
            "About 60 hours a week, with no 5-hour limit.",
        ])
        XCTAssertEqual(plans.map(RelayPlanText.button), ["Start with Free", "Choose Pro", "Choose Ultra"])
        XCTAssertEqual(plans.map(RelayPlanText.audience), ["To try it.", "For everyday use.", "For long days."])
        XCTAssertEqual(RelayPlanText.footer(plans),
                       "US dollars, plus taxes. You pay in your browser, and can change plan later.")
    }

    func testTheWordsFollowOtherFigures() {
        func plan(_ name: String, session: Int, week: Int, month: RelayPlan.Price? = nil) -> RelayPlan {
            RelayPlan(name: name, sessionHours: 5, sessionMinutes: session, weekHours: 168, weekMinutes: week, month: month)
        }
        let price = RelayPlan.Price(amount: 950, currency: "eur")
        let unlimited = plan("free", session: 10_000_000, week: 10_000_000)
        let team = plan("team", session: 45, week: 200, month: price)
        XCTAssertEqual(RelayPlanText.limits(unlimited), "No limit on time.")
        XCTAssertNil(RelayPlanText.comparison(team, with: unlimited))
        XCTAssertNil(RelayPlanText.comparison(unlimited, with: unlimited))
        XCTAssertNil(RelayPlanText.comparison(team, with: plan("free", session: 30, week: 180)), "200 is no whole multiple")
        XCTAssertEqual(RelayPlanText.limits(team), "About 45 minutes every 5 hours, 200 minutes a week.")
        XCTAssertEqual(RelayPlanText.limits(plan("x", session: 60, week: 10_080)), "About 1 hour every 5 hours, with no other limit.")
        XCTAssertNil(RelayPlanText.audience(team))
        XCTAssertEqual(RelayPlanText.price(team, among: [unlimited, team]), "€9.50")
        XCTAssertEqual(RelayPlanText.price(unlimited, among: [unlimited, team]), "€0")
        XCTAssertEqual(RelayPlanText.money(1200, currency: "jpy"), "¥1,200")
        XCTAssertTrue(RelayPlanText.footer([unlimited, team]).hasPrefix("EUR, plus taxes."))
    }

    func testOnlyAPlanWithAPriceIsLeftToPay() throws {
        let plans = try XCTUnwrap(read(Self.onSale)).plans
        XCTAssertNil(RelayPlanChoice(plans[0], among: plans))
        XCTAssertEqual(RelayPlanChoice(plans[2], among: plans)?.free.name, "free")
    }
}
