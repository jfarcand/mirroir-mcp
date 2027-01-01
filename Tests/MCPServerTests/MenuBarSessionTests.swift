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
// ABOUTME: Tests for the menu bar session: closing the setup at each step, late frames, the switch, requests and grants.
// ABOUTME: Runs the real console on the test harness; its system is a double, so no agent, relay or phone is touched.

import Foundation
import HelperLib
import XCTest
@testable import mirroir_mcp

@MainActor
final class MenuBarSessionTests: XCTestCase {

    /// What the session changed outside the console.
    private final class Changes: @unchecked Sendable {
        // @unchecked Sendable: every property is guarded by `lock`.
        private let lock = NSLock()
        private var switches: [Bool] = []
        func add(_ on: Bool) { lock.withLock { switches.append(on) } }
        var all: [Bool] { lock.withLock { switches } }
    }

    private struct Refused: Error {}

    /// The apps with access, held in memory as the state files hold them.
    private final class Access: @unchecked Sendable {
        private let lock = NSLock()
        private var apps: [ConnectedApp]
        init(_ apps: [ConnectedApp] = []) { self.apps = apps }
        var all: [ConnectedApp] { lock.withLock { apps } }
        func set(_ access: AppAccess, _ id: String) {
            lock.withLock { apps.firstIndex { $0.id == id }.map { apps[$0].access = access } }
        }
    }

    private func session(_ harness: ConsoleHarness, _ changes: Changes = Changes(), agentVersion: String? = nil,
                         access: Access = Access(), newerVersion: @escaping @Sendable () -> String? = { nil },
                         checkForUpdate: @escaping @Sendable () -> UpdateCheck.Answer = { .off }, relayOffer: @escaping @Sendable () -> RelayOffer? = { nil },
                         installUpdate: @escaping @Sendable (String) throws -> String? = { _ in nil },
                         trust: @escaping @Sendable ([CertificateAlarm]) throws -> Void = { _ in },
                         startWait: TimeInterval = 20) -> MenuBarSession {
        MenuBarSession(system: MenuBarSystem(
            console: harness.dependencies(), enrolment: { harness.read(\.enrolment) }, alarms: { _ in [] },
            isPaused: { false }, setPaused: { _ in },
            setRelay: { on, _ in
                changes.add(on)
                harness.set { $0.agentInstalled = on }
            },
            apps: { access.all }, setAccess: { access.set($0, $1) }, revokeEveryApp: {}, trust: trust, viewerOn: { false }, viewerLink: { "" }, opensAtLogin: { false }, setOpensAtLogin: { _ in },
            agentVersion: { agentVersion },
            hasAgent: { harness.read(\.agentInstalled) }, installAgent: { harness.set { $0.agentInstalled = true } },
            localAccess: { .custom }, setLocalAccess: { _ in }, phoneAppRules: { PhoneAppRules() }, setPhoneAppRule: { _, _ in }, localApps: { [] }, connectLocalApp: { _ in }, localAppSettings: { "" }, newerVersion: newerVersion, checkForUpdate: checkForUpdate, installUpdate: installUpdate, phoneApps: { [] }, connectPhone: {}, relayOffer: relayOffer, notify: { _, _ in }), startWait: startWait)
    }

    private func enrolled(agent: Bool = true) -> ConsoleHarness {
        let harness = ConsoleHarness()
        harness.set {
            $0.enrolment = ConsoleHarness.enrolled(at: $0.clock)
            $0.agentInstalled = agent
        }
        return harness
    }

    func testAChangeOfAccessShowsAtOnceAndAFailureIsSaid() {
        let access = Access([ConnectedApp(id: "g1", selfName: "Claude", host: "claude.ai", isViewer: false,
                                          access: AppAccess(rules: .lookOnly))])
        let session = session(ConsoleHarness(), access: access)
        session.refresh()
        session.setAccess(AppAccess(name: "Marie", rules: .chosen), for: "g1")
        XCTAssertEqual(session.facts.apps.map(\.name), ["Marie"])
        XCTAssertEqual(session.facts.apps.first?.access.rules, .chosen)
        XCTAssertNil(session.facts.failure)
    }

    func testWhatIsChosenForAWaitingRequestIsSentToTheAgent() async throws {
        let request = try ConsoleHarness.request("claude", code: "WDJB-MKLX", redirect: "https://claude.ai/callback")
        let opener = ScriptedApprovalOpener([ScriptedApprovalChannel([.pending([request])])])
        let harness = ConsoleHarness(approvals: opener)
        harness.set {
            $0.enrolment = ConsoleHarness.enrolled(at: $0.clock)
            $0.agentInstalled = true
        }
        let session = session(harness)
        await wait(session, "the request") { session.facts.panel?.pending.isEmpty == false }
        let code = try XCTUnwrap(session.facts.panel?.pending.first?.code)
        XCTAssertEqual(session.rules(ofRequest: code), .lookOnly)
        session.choose(.chosen, code: code)
        XCTAssertEqual(session.rules(ofRequest: code), .chosen, "shown before the agent answers")
        await wait(session, "the choice") {
            opener.channels.first?.sent.contains(.choose(code: code, rules: .chosen)) == true
        }
        session.stop()
    }

    /// Wait until `done`, reading the facts as the session's timer does.
    private func wait(_ session: MenuBarSession, _ what: String, seconds: TimeInterval = 20,
                      until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            guard Date() < end else { return XCTFail("timed out waiting for \(what)") }
            session.refresh()
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    /// Answer each question of the setup until `screen` shows.
    private func walk(_ session: MenuBarSession, to screen: RelayConsoleSnapshot.Screen) async {
        await wait(session, "\(screen)") {
            guard let frame = session.setup else { return false }
            if frame.screen == screen { return true }
            if frame.screen == .confirm { session.send(.confirmYes) }
            if frame.screen == .terms, frame.terms != nil { session.send(.acceptTerms) }
            return false
        }
    }

    func testAPairedMacWithItsRelayOnShowsThePanel() async {
        let session = session(enrolled())
        defer { session.stop() }
        await wait(session, "the panel") { session.facts.panel?.panel != nil }
        XCTAssertNil(session.setup)
        XCTAssertFalse(session.facts.setupUnfinished)
    }

    func testDoneOnTheLastStepLeavesALiveMenu() async {
        let harness = ConsoleHarness()
        let session = session(harness)
        defer { session.stop() }
        session.beginSetup(pairsAgain: false)
        await walk(session, to: .connect)
        session.closeSetup()
        await wait(session, "the panel after Done") { session.facts.panel?.panel != nil }
        XCTAssertNotNil(MenuBarModel.relaySwitch(session.facts))
        XCTAssertNotEqual(MenuBarModel.relayDetail(session.facts), RelayConsoleText.tunnelConnecting)
    }

    func testClosingBeforeTheTermsAreAgreedInstallsNothing() async {
        let harness = ConsoleHarness()
        let session = session(harness)
        defer { session.stop() }
        session.beginSetup(pairsAgain: false)
        await walk(session, to: .terms)
        session.closeSetup()
        XCTAssertNil(session.setup)
        for _ in 0..<20 {
            session.refresh()
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(harness.read(\.installs), [])
        XCTAssertFalse(session.facts.setupUnfinished)
    }

    func testASetupClosedWhileAGrantIsMissingCanBeContinued() async {
        let harness = ConsoleHarness()
        harness.set {
            $0.health = RelayAgentHealth.report(text: CaptureHealthLine.line(
                captureMs: 0, captured: false, miss: nil, screenRecordingGranted: false, grantee: nil))
        }
        let session = session(harness)
        defer { session.stop() }
        session.beginSetup(pairsAgain: false)
        await walk(session, to: .start)
        session.closeSetup()
        XCTAssertTrue(session.facts.setupUnfinished)
        XCTAssertEqual(MenuBarModel.notices(session.facts).map(\.action), [.pair])
        session.beginSetup(pairsAgain: false)
        XCTAssertEqual(session.setup?.screen, .start, "the window shows where the setup is, not a second one")
        XCTAssertEqual(harness.read(\.newKeys), [false], "one pairing only")
    }

    func testPairingAgainWhileASetupIsClosedStartsANewOne() async {
        let harness = ConsoleHarness()
        harness.set {
            $0.health = RelayAgentHealth.report(text: CaptureHealthLine.line(
                captureMs: 0, captured: false, miss: nil, screenRecordingGranted: false, grantee: nil))
        }
        let session = session(harness)
        defer { session.stop() }
        session.beginSetup(pairsAgain: false)
        await walk(session, to: .start)
        session.closeSetup()
        session.beginSetup(pairsAgain: true)
        await walk(session, to: .terms)
        XCTAssertEqual(harness.read(\.newKeys), [false, true])
    }

    func testTurningTheRelayOffEndsThePanelAndOnBringsItBack() async {
        let changes = Changes()
        let session = session(enrolled(), changes)
        defer { session.stop() }
        await wait(session, "the panel") { session.facts.panel?.panel != nil }
        session.setRelay(on: false)
        XCTAssertTrue(session.isChangingAgent, "quit waits for the change")
        await wait(session, "off") { !session.facts.switching }
        XCTAssertFalse(session.facts.relayOn)
        XCTAssertNil(session.facts.panel)
        for _ in 0..<20 { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNil(session.facts.panel, "a late frame of the ended console is dropped")
        session.setRelay(on: true)
        await wait(session, "the panel again") { session.facts.panel?.panel != nil }
        XCTAssertEqual(changes.all, [false, true])
    }

    func testTheRelayHasTimeToConnectOnceItIsTurnedOn() async {
        let session = session(enrolled(), startWait: 0.5)
        defer { session.stop() }
        session.refresh()
        XCTAssertFalse(session.facts.starting)
        session.setRelay(on: true)
        await wait(session, "the start") { session.facts.starting }
        await wait(session, "its end") {
            session.refresh()
            return !session.facts.starting
        }
    }

    func testAnAlarmThatCannotBeAcceptedLeavesTheRelayAlone() async {
        let changes = Changes()
        let session = session(enrolled(), changes, trust: { _ in throw Refused() })
        defer { session.stop() }
        session.refresh()
        session.trustAlarms()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(changes.all, [])
        XCTAssertNotNil(session.facts.failure)
    }

    func testAMissingGrantIsReadAsSoonAsTheRelayIsOn() async {
        let harness = enrolled(agent: false)
        harness.set {
            $0.health = RelayAgentHealth.report(text: CaptureHealthLine.line(
                captureMs: 0, captured: false, miss: nil, screenRecordingGranted: false, grantee: nil))
        }
        let session = session(harness)
        defer { session.stop() }
        session.start()
        XCTAssertNil(session.facts.missingGrant)
        session.setRelay(on: true)
        await wait(session, "the missing grant", seconds: 10) { session.facts.missingGrant != nil }
    }

    func testAnUpdateReopensTheAppAndAFailedOneIsSaidAndCanBeTriedAgain() async {
        let failing = Changes()
        failing.add(true)
        let session = session(enrolled(), newerVersion: { "9.1.0" }, installUpdate: { version in
            XCTAssertEqual(version, "9.1.0")
            if failing.all.count == 1 { throw AppUpdate.Failure.notOurs }
            return "the agent did not start"
        })
        defer { session.stop() }
        session.start()
        await wait(session, "the newer release") { session.facts.update == "9.1.0" }
        var reopened = 0
        session.installUpdate("9.1.0") { reopened += 1 }
        XCTAssertTrue(session.isChangingAgent, "quit waits for it")
        session.installUpdate("9.1.0") { XCTFail("a second click started another one") }
        await wait(session, "the failure") { session.facts.failure != nil }
        XCTAssertEqual(session.facts.failure, AppUpdate.Failure.notOurs.localizedDescription)
        XCTAssertEqual(reopened, 0)
        failing.add(false)
        session.installUpdate("9.1.0") { reopened += 1 }
        await wait(session, "the restart") { reopened == 1 }
        XCTAssertNil(session.facts.failure, "the updated app offers the agent again")
    }

    func testAskingForUpdatesAsksOnceAndKeepsTheAnswerUntilItWasRead() async {
        let asked = Changes()
        let gate = DispatchSemaphore(value: 0)
        let session = session(enrolled(), checkForUpdate: {
            asked.add(true)
            gate.wait()
            return asked.all.count == 1 ? .latest("9.0.0") : .newer("9.1.0")
        })
        defer { session.stop() }
        var answered = 0
        session.checkForUpdates { answered += 1 }
        session.checkForUpdates { XCTFail("a second click started another check") }
        session.forgetUpdateAnswer()
        XCTAssertEqual(session.facts.askedCheck, .asking, "a menu that closes meanwhile loses nothing")
        gate.signal()
        await wait(session, "the answer") { answered == 1 }
        XCTAssertEqual(session.facts.askedCheck, .answered(.latest("9.0.0")))
        XCTAssertNil(session.facts.update)
        session.forgetUpdateAnswer()
        XCTAssertNil(session.facts.askedCheck)
        gate.signal()
        session.checkForUpdates { answered += 1 }
        await wait(session, "the second answer") { answered == 2 }
        XCTAssertEqual(session.facts.update, "9.1.0")
    }

    func testALookThatFailsDoesNotHideAKnownRelease() async {
        let looks = Changes()
        let session = session(enrolled(), newerVersion: {
            looks.add(true)
            return looks.all.count == 1 ? "9.1.0" : nil
        })
        defer { session.stop() }
        session.readUpdates()
        await wait(session, "the newer release") { session.facts.update == "9.1.0" }
        session.updateReads?.cancel()
        session.readUpdates()
        await wait(session, "the failed look") { looks.all.count == 2 }
        // What the look found reaches the facts a few turns later.
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 10_000_000)
            XCTAssertEqual(session.facts.update, "9.1.0")
        }
    }

    // MARK: - The plans

    private func pro() throws -> RelayPlanChoice {
        let offer = try XCTUnwrap(RelayOffer.read(Data(RelayOfferTests.onSale.utf8)))
        return try XCTUnwrap(RelayPlanChoice(offer.plans[1], among: offer.plans))
    }

    func testTheRelaysOfferIsShownUnlessTheWindowWasClosedMeanwhile() async throws {
        let offer = RelayOffer.read(Data(RelayOfferTests.onSale.utf8))
        let session = session(ConsoleHarness(), relayOffer: { offer })
        var shown: [RelayOffer] = []
        session.readOffer { shown.append($0) }
        await wait(session, "the offer") { shown.count == 1 }
        XCTAssertEqual(shown.first, offer)

        let silent = self.session(ConsoleHarness())
        silent.readOffer { shown.append($0) }
        await wait(silent, "the end of the wait") { shown.count == 2 }
        XCTAssertEqual(shown.last?.firstStep, .invitation, "a relay that does not say is by invitation")

        let gate = DispatchSemaphore(value: 0)
        let slow = self.session(ConsoleHarness(), relayOffer: {
            gate.wait()
            return offer
        })
        slow.readOffer { shown.append($0) }
        slow.closeSetup()
        gate.signal()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(shown.count, 2, "a closed window stays closed")
    }

    func testAPaidPlanWaitsForTheEndOfThePairingAndForgottenWithItsWindow() async throws {
        let session = session(ConsoleHarness())
        defer { session.stop() }
        let choice = try pro()
        session.beginSetup(pairsAgain: false, plan: choice)
        await walk(session, to: .connect)
        XCTAssertEqual(session.planChoice, choice)
        XCTAssertEqual(session.paymentPage, "https://\(ConsoleHarness.enrolled(at: Date()).relayURL.dropFirst(8))/usage#plan")
        session.closeSetup()
        XCTAssertNil(session.planChoice)
    }

    func testAPlanChosenForAPairingThatWasGivenUpIsForgotten() async throws {
        let session = session(ConsoleHarness())
        defer { session.stop() }
        session.onPlanToPay = { XCTFail("nothing was set up") }
        session.beginSetup(pairsAgain: false, plan: try pro())
        await walk(session, to: .terms)
        session.closeSetup()
        XCTAssertNil(session.planChoice)
    }

    func testAPaidPlanIsAskedForWhenTheSetupEndsWithItsWindowClosed() async throws {
        let harness = ConsoleHarness()
        harness.set {
            $0.health = RelayAgentHealth.report(text: CaptureHealthLine.line(
                captureMs: 0, captured: false, miss: nil, screenRecordingGranted: false, grantee: nil))
        }
        let session = session(harness)
        defer { session.stop() }
        var asked = 0
        session.onPlanToPay = { asked += 1 }
        let choice = try pro()
        session.beginSetup(pairsAgain: false, plan: choice)
        await walk(session, to: .start)
        session.closeSetup()
        XCTAssertEqual(session.planChoice, choice)
        session.beginSetup(pairsAgain: false)
        XCTAssertEqual(session.planChoice, choice, "a setup that goes on keeps its plan")
        session.closeSetup()
        XCTAssertEqual(asked, 0)
        let ready = ConsoleHarness().read(\.health)
        harness.set { $0.health = ready }
        await wait(session, "the plan to pay") { asked == 1 }
        XCTAssertEqual(session.planChoice, choice)
    }

    func testAnAgentOlderThanTheAppIsSaid() {
        let older = session(enrolled(), agentVersion: "0.9.0")
        let same = session(enrolled(), agentVersion: MirroirVersion.current)
        defer {
            older.stop()
            same.stop()
        }
        older.refresh()
        same.refresh()
        XCTAssertTrue(older.facts.agentOutdated)
        XCTAssertFalse(same.facts.agentOutdated)
        XCTAssertFalse(MenuBarSession.isOlder("0.10.0", than: "0.9.0"), "compared as numbers")
        XCTAssertFalse(MenuBarSession.isOlder(nil, than: "0.9.0"))
    }
}
