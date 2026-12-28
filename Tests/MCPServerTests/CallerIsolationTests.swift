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
// ABOUTME: Two clients of one serve never read back each other's steps: run_steps drafts and the repeated-sequence offer.
// ABOUTME: Driven through the HTTP endpoint with two access tokens, so the caller is the one the listener verified.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

final class CallerIsolationTests: TwoClientServerCase {

    private func runSteps(_ steps: [String], task: String, bearer: String) throws -> String {
        try call("run_steps", ["steps": .array(steps.map { .string($0) }), "task": .string(task)], bearer: bearer)
    }

    // MARK: - run_steps drafts

    func testATaskLabelGivesAnotherClientNoneOfTheFirstClientsSteps() throws {
        _ = try runSteps(["tap: Search", "type: alice-secret"], task: "order", bearer: alice)

        let bobs = try runSteps(["press_key: return"], task: "order", bearer: bob)
        XCTAssertTrue(bobs.contains("(1 run(s), 1 step(s))"), bobs)
        XCTAssertFalse(bobs.contains("alice-secret"), bobs)

        let alices = try runSteps(["press_key: return"], task: "order", bearer: alice)
        XCTAssertTrue(alices.contains("(2 run(s), 3 step(s))"), alices)
        XCTAssertTrue(alices.contains("alice-secret"), "a client still gets its own draft back: \(alices)")
    }

    // MARK: - The repeated-sequence offer

    func testAnotherClientsCallsNeverCompleteOrAppearInAnOffer() throws {
        let tap: [String: JSONValue] = ["text": .string("Search")]
        _ = try call("tap", tap, bearer: alice)
        _ = try call("type_text", ["text": .string("alice-secret")], bearer: alice)
        // Bob repeats the shape: with one shared list his second call would
        // complete it and be handed Alice's typed text.
        let first = try call("tap", tap, bearer: bob)
        let second = try call("type_text", ["text": .string("bob-text")], bearer: bob)
        XCTAssertFalse(first.contains("run_steps"), first)
        XCTAssertFalse(second.contains("run_steps"), second)
        XCTAssertFalse(second.contains("alice-secret"), second)

        // Alice's own second run still earns her the offer, with her text only.
        _ = try call("tap", tap, bearer: alice)
        let offer = try call("type_text", ["text": .string("alice-again")], bearer: alice)
        XCTAssertTrue(offer.contains("You have now run this sequence twice"), offer)
        XCTAssertTrue(offer.contains("type: alice-again"), offer)
        XCTAssertFalse(offer.contains("bob-text"), offer)
    }

    func testAStaticTokenHolderIsTheOwnerAndAGrantNeverIs() throws {
        // The same server reached with the loopback serve token: the owner's
        // drafts are not a grant's, and a grant's are not the owner's.
        let serveToken = String(repeating: "t", count: ServeToken.minimumLength)
        let oauth = try XCTUnwrap(config)
        _ = try runSteps(["type: alice-secret"], task: "order", bearer: alice)
        config = MCPHTTPEndpoint.Config(gate: AccessGate(credential: .serveToken(serveToken)), allowedOrigins: [])
        let owners = try runSteps(["press_key: return"], task: "order", bearer: serveToken)
        XCTAssertTrue(owners.contains("(1 run(s), 1 step(s))"), owners)
        XCTAssertFalse(owners.contains("alice-secret"), owners)
        config = oauth
        let alices = try runSteps(["press_key: return"], task: "order", bearer: alice)
        XCTAssertTrue(alices.contains("(2 run(s), 2 step(s))"), alices)
    }

    func testTheViewersInputIsNeverKeptForAnOffer() {
        let advisor = RepeatedSequenceAdvisor()
        func type(_ text: String, _ caller: ToolCaller) -> String? {
            advisor.observe(tool: "type_text", arguments: ["text": .string(text)], failed: false, caller: caller)
        }
        func home(_ caller: ToolCaller) -> String? {
            advisor.observe(tool: "press_home", arguments: [:], failed: false, caller: caller)
        }
        XCTAssertNil(home(.viewer))
        XCTAssertNil(type("typed-in-the-viewer", .viewer))
        XCTAssertNil(home(.viewer))
        XCTAssertNil(type("typed-in-the-viewer", .viewer), "the viewer is a person at the screen: no offer")
        XCTAssertNil(home(.owner))
        XCTAssertNil(type("one", .owner))
        XCTAssertNil(home(.owner))
        let offer = type("two", .owner)
        XCTAssertNotNil(offer, "the owner's own second run still earns the offer")
        XCTAssertFalse(offer?.contains("typed-in-the-viewer") ?? true, offer ?? "")
    }

    func testTheCallerIsTheViewerInsideItsScopeAndTheGrantOtherwise() {
        XCTAssertEqual(ToolCaller.of(MCPCallControl()), .owner)
        XCTAssertEqual(ToolCaller.of(MCPCallControl(caller: "g1")), .grant("g1"))
        ViewerCallScope.$current.withValue(ViewerCallScope.Call(frameWindowSize: nil)) {
            XCTAssertEqual(ToolCaller.of(MCPCallControl(caller: "g1")), .viewer)
        }
    }

    func testOnlyABoundedNumberOfCallersIsRemembered() {
        let advisor = RepeatedSequenceAdvisor()
        func run(_ caller: ToolCaller) -> String? {
            _ = advisor.observe(tool: "press_home", arguments: [:], failed: false, caller: caller)
            return advisor.observe(tool: "type_text", arguments: ["text": .string("x")], failed: false, caller: caller)
        }
        XCTAssertNil(run(.grant("first")))
        for index in 0 ..< RepeatedSequenceAdvisor.maxCallers {
            XCTAssertNil(run(.grant("other-\(index)")))
        }
        XCTAssertNil(run(.grant("first")), "the first caller was dropped, so this is its first run again")
    }
}
