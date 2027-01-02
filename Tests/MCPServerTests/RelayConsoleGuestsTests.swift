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
// ABOUTME: The guests screens of the terminal app: what each key does, and to whom.
// ABOUTME: A key meant for a screen that has just closed, or for what was not drawn, acts on nobody.

import HelperLib
import XCTest
@testable import mirroir_mcp

final class RelayConsoleGuestsTests: GuestScreensTestCase {

    // MARK: - Sharing

    func testSharingWithSomebodyShowsTheirLinkOnce() throws {
        try screen(with: "The iPhone is shared with nobody.")
        XCTAssertEqual(keys(), ["n", "esc", "q"])
        press(.character("n"))
        XCTAssertFalse(keys().contains("q"), "a name can hold a q")
        type("Jacqueline")
        try screen(with: "> Who Jacqueline_", "For 8h", "Until ", "30 days at most.", "Jacqueline cannot tap or type")
        press(.down)
        type("2d")
        try screen(with: "> For 2d_")
        press(.enter)
        let shown = try screen(with: "Jacqueline's private link", "https://mac.example.com/share?t=", "The link alone lets nobody in.")
        let link = try XCTUnwrap(guests.snapshot().link)
        XCTAssertTrue(shown.contains(link))
        XCTAssertEqual(engine.list().shares.first?.endsAt.timeIntervalSinceNow ?? 0, 2 * 86_400, accuracy: 60)
        press(.escape)
        XCTAssertFalse(try screen(with: "Jacqueline").contains(link))
        XCTAssertNil(guests.snapshot().link)
    }

    func testWhatIsTypedWrongIsSaidAndKept() throws {
        _ = try share("Priya")
        press(.character("n"), .enter)
        try screen(with: "Give the person's name.")
        type("priya")
        press(.down)
        type("40d")
        try screen(with: "Type a number and m, h or d")
        press(.enter)
        XCTAssertEqual(engine.list().shares.count, 1)
        press(.backspace, .backspace, .backspace)
        type("3h")
        press(.enter)
        try screen(with: "The iPhone is already shared with Priya. Use another name.", "Who priya")
        press(.escape)
        try screen(with: "Guests")
    }

    func testALinkStaysOnScreenWhenServeStops() throws {
        try screen(with: "shared with nobody")
        press(.character("n"))
        type("Leo")
        press(.enter)
        let link = try XCTUnwrap(guests.snapshot().link)
        server.stop()
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(guests.snapshot().link, link)
    }

    // MARK: - Letting somebody in

    func testTheMarkAndTheCodeAreShownUntilTheGuestIsIn() throws {
        let priya = try share("Priya")
        ask(priya.token)
        try screen(with: "Priya is waiting: select them and press enter.", "> Priya waiting for you")
        XCTAssertFalse(text(guests.snapshot()).contains("482"), "no code on the list")
        press(.enter)
        try screen(with: "1. Ask Priya which mark", "Firefox on Windows, as reported", "198.51.100.61, as reported")
        let shown = steps()
        XCTAssertEqual(shown.count, 2)
        XCTAssertFalse(submit("1"))
        try screen(with: "1 wrong code so far.")
        XCTAssertEqual(steps(), shown)
        XCTAssertTrue(submit(shown[1]))
        let after = try screen(with: "Priya is in: Firefox on Windows, as reported.", "Nobody is watching.")
        XCTAssertFalse(after.contains(shown[1]))
        XCTAssertNil(selected())
        press(.character("x"), .enter)
        XCTAssertEqual(engine.list().shares.count, 1, "an x meant to refuse, a moment too late, ends nobody")
        press(.down, .enter)
        try screen(with: "Browser Firefox on Windows", "Refused 1 wrong code")
    }

    func testACodeWorksOnlyWhileItsScreenIsOpen() throws {
        let priya = try share("Priya")
        ask(priya.token)
        try screen(with: "> Priya waiting for you")
        press(.enter)
        try screen(with: "2. Then read them this code")
        let code = steps()[1]
        press(.escape)
        // The first window this serve opened; it sees the closed connection on a thread of its own.
        let window = GuestAdmissionDesk.WindowID(value: 1)
        XCTAssertTrue(eventually { self.engine.desk.shown(in: window) == nil })
        XCTAssertFalse(submit(code))
        XCTAssertNil(engine.list().shares.first?.admittedAt)
    }

    func testRefusingCancelsTheLinkAndASecondPressEndsNothing() throws {
        let priya = try share("Priya")
        ask(priya.token)
        try screen(with: "> Priya waiting for you")
        press(.enter)
        try screen(with: "2. Then read them this code")
        press(.character("x"))
        try screen(with: "Refused, and the link is cancelled.", "Priya's share stays.")
        press(.character("x"), .character("x"))
        XCTAssertEqual(engine.list().shares.map(\.name), ["Priya"])
        press(.character("l"))
        try screen(with: "Priya's private link")
        XCTAssertFalse(try XCTUnwrap(guests.snapshot().link).contains(priya.token))
    }

    func testTwoBrowsersOnOneLinkTakeTheCodeAwayAndXDoesNothing() throws {
        let priya = try share("Priya")
        ask(priya.token)
        try screen(with: "> Priya waiting for you")
        press(.enter)
        try screen(with: "2. Then read them this code")
        let code = steps()[1]
        ask(priya.token, from: "mallory", "Chrome on Android")
        try screen(with: "Two browsers opened this link.", "Firefox on Windows", "Chrome on Android", "Neither was let in")
        XCTAssertEqual(steps(), [])
        XCTAssertEqual(keys(), ["l", "esc"])
        press(.character("x"))
        XCTAssertEqual(engine.list().shares.count, 1, "x refuses a request, it never ends a share here")
        XCTAssertFalse(submit(code))
        XCTAssertFalse(submit(code, from: "mallory"))
    }

    // MARK: - Ending

    func testAnEndActsOnTheSelectedPersonAndASecondPressOnNobody() throws {
        let people = try ["Ada", "Ben", "Cleo"].map { try share($0) }
        try screen(with: "Ada", "Ben", "Cleo")
        press(.down)
        let name = try XCTUnwrap(selected())
        press(.character("x"))
        try screen(with: "\(name)'s share has ended.")
        XCTAssertEqual(guests.snapshot().lines[1].kind, .notice, "in sight however long the list is")
        XCTAssertNil(selected())
        XCTAssertFalse(keys().contains("x"))
        press(.character("x"), .enter)
        XCTAssertEqual(engine.list().shares.count, people.count - 1)
        XCTAssertFalse(engine.list().shares.contains { $0.name == name })
    }

    func testTheSelectionFollowsThePersonWhenTheListChanges() throws {
        _ = try share("Ada")
        let ben = try share("Ben")
        try screen(with: "Ada", "Ben")
        while selected() != "Ada" { press(.up) }
        ask(ben.token)
        try screen(with: "Ben waiting for you")
        XCTAssertEqual(guests.snapshot().lines.first { $0.kind == .row }?.name, "Ben", "who waits comes first")
        XCTAssertEqual(selected(), "Ada")
        press(.character("x"))
        XCTAssertEqual(engine.list().shares.map(\.name), ["Ben"])
    }

    func testStopAllAsksFirst() throws {
        _ = (try share("Ada"), try share("Ben"))
        try screen(with: "Ada", "Ben")
        press(.character("s"))
        try screen(with: "This ends 2 shares.", "Each person will need a new link.")
        press(.character("s"), .enter, .character("x"))
        XCTAssertEqual(engine.list().shares.count, 2)
        press(.escape, .character("s"), .character("y"))
        try screen(with: "Every share has ended.", "The iPhone is shared with nobody.")
        XCTAssertEqual(engine.list().shares, [])
    }

    func testAnEndThatIsNotSavedStaysSelectedAndCanBeTriedAgain() throws {
        _ = try share("Robin")
        try screen(with: "> Robin")
        try directory.setWrites(of: "shares.json", possible: false)
        try directory.setWritable(false)
        press(.character("x"))
        try screen(with: "One end is not saved.", "> Robin ended, not saved", "after a restart, Robin could come back", "then press x")
        press(.enter)
        try screen(with: "Now ended, not saved")
        press(.character("l"), .character("e"))
        try screen(with: "Now ended, not saved")
        try directory.setWritable(true)
        try directory.setWrites(of: "shares.json", possible: true)
        press(.character("x"))
        try screen(with: "The iPhone is shared with nobody.")
    }

    func testAPersonWhoseShareEndsElsewhereClosesTheirPage() throws {
        let ada = try share("Ada")
        try screen(with: "> Ada")
        press(.enter, .character("e"))
        try screen(with: "More time for Ada", "> For 8h_")
        _ = engine.end(ada.id, from: .page)
        try screen(with: "That share has ended.", "The iPhone is shared with nobody.")
    }

    func testMoreTimeCountsFromNow() throws {
        let ada = try share("Ada")
        try screen(with: "> Ada")
        press(.enter)
        try screen(with: "Guest Ada", "nobody was let in yet", "Ada has a link to use before")
        press(.character("e"))
        type("5h")
        press(.enter)
        try screen(with: "Ada can watch until", "no new link and no new code")
        XCTAssertEqual(engine.registry.share(ada.id)?.endsAt.timeIntervalSinceNow ?? 0, 5 * 3_600, accuracy: 60)
    }

    // MARK: - The owner's browsers

    func testASignInCodeIsOnItsOwnScreenAndNeverInAGuestsWords() throws {
        XCTAssertTrue(signIn.browser.ask(waiting: "cookie", label: "Chrome on Mac", address: "192.0.2.8"))
        try screen(with: "A browser asks to sign in as you. Press b to see its code.")
        press(.character("b"))
        try screen(with: "Sign a browser in as you", "Chrome on Mac", "Browser and address as reported.", "Never give this code to anyone, a guest included.")
        let code = try XCTUnwrap(steps().first)
        guard case .signedIn = signIn.browser.submit(waiting: "cookie", typed: code) else { return XCTFail("the code is right") }
        try screen(with: "Signed in as you: Chrome on Mac.", "Guests")
    }

    func testASignInCanBeRefused() throws {
        XCTAssertTrue(signIn.browser.ask(waiting: "cookie", label: "Chrome on Mac", address: "192.0.2.8"))
        try screen(with: "Press b to see its code.")
        press(.character("b"))
        try screen(with: "Type this code on that page")
        let code = try XCTUnwrap(steps().first)
        press(.character("x"))
        try screen(with: "No browser asks to sign in now.")
        if case .signedIn = signIn.browser.submit(waiting: "cookie", typed: code) { XCTFail("it was refused") }
    }

    func testXMeantForAStrangersSignInEndsNobodyOnceTheOwnersOwnIsIn() throws {
        _ = try share("Robin")
        try screen(with: "> Robin")
        XCTAssertTrue(signIn.browser.ask(waiting: "stranger", label: "Chrome on Linux", address: "203.0.113.9"))
        XCTAssertTrue(signIn.browser.ask(waiting: "mine", label: "Safari on Mac", address: "192.0.2.8"))
        try screen(with: "Press b")
        press(.character("b"))
        try screen(with: "Safari on Mac", "Chrome on Linux")
        guard case .signedIn = signIn.browser.submit(waiting: "mine", typed: try XCTUnwrap(steps().first)) else {
            return XCTFail("the newest is first")
        }
        try screen(with: "Signed in as you: Safari on Mac.")
        press(.character("x"), .enter)
        XCTAssertEqual(engine.list().shares.map(\.name), ["Robin"])
        try screen(with: "Press b")
    }

    func testXRefusesOnlyTheSignInsThatWereDrawn() throws {
        func ask(_ number: Int) {
            XCTAssertTrue(signIn.browser.ask(waiting: "cookie\(number)", label: "Browser \(number)", address: "203.0.113.\(number)"))
        }
        for number in 1...6 { ask(number) }
        try screen(with: "Press b")
        press(.character("b"))
        let shown = try screen(with: "Browser 6", "Browser 5", "4 more ask.", "Never give this code to anyone")
        XCTAssertFalse(shown.contains("Browser 4"))
        ask(7)
        Thread.sleep(forTimeInterval: 0.3)
        press(.character("x"))
        XCTAssertTrue(eventually { self.signIn.desk.waiting().count == 5 })
        try screen(with: "Browser 7", "Browser 4", "3 more ask.")
    }

    // MARK: - The whole app

    func testFromThePanelToALinkCopiedAndBack() throws {
        let harness = ConsoleHarness()
        harness.set {
            $0.enrolment = ConsoleHarness.enrolled(at: $0.clock)
            $0.agentInstalled = true
        }
        var dependencies = harness.dependencies()
        dependencies.sharing = directory.path
        dependencies.now = { Date() }
        let typed = "Leo".map { character in
            ScriptedConsoleDisplay.Step.on(.guests, .key(.character(character)))
        }
        let display = ScriptedConsoleDisplay([
            .on(.panel, .key(.character("n"))),
            .on(.panel, .key(.character("g"))),
            .when({ $0.guests?.keys.contains { $0.key == "n" } == true }, .key(.character("n"))),
        ] + typed + [
            .on(.guests, .key(.enter)),
            .when({ $0.guests?.link != nil }, .copy(.link)),
            .when({ snapshot in
                guard snapshot.message?.text.contains("the link") == true else { return false }
                // A link stays a moment, whatever is typed.
                Thread.sleep(forTimeInterval: TimingConstants.sharingLinkHoldSeconds)
                return true
            }, .key(.escape)),
            .on(.guests, .key(.escape)),
            .when({ $0.screen == .panel && $0.panel?.guests != nil }, .quit),
        ])
        XCTAssertEqual(RelayConsole(dependencies: dependencies).run(on: display), 0)
        XCTAssertFalse(display.timedOut, "screens drawn: \(display.screens)")
        XCTAssertEqual(display.screens, [.panel, .guests, .panel])
        let link = try XCTUnwrap(display.drawn.compactMap { $0.guests?.link }.first)
        XCTAssertEqual(harness.read(\.copied), [link])
        XCTAssertEqual(display.drawn.last?.panel?.guests?.detail, "shared with 1 person, nobody is watching")
        XCTAssertFalse(try XCTUnwrap(display.drawnJSON.last).contains(link), "the link leaves with its screen")
    }
}
