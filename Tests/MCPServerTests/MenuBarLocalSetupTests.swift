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
// ABOUTME: Tests of setting mirroir up on a Mac with no relay: the agent, its permissions, then the apps of this Mac.
// ABOUTME: Runs the setup and the session on scripted answers of the agent, and reads the agent's own arguments.

import Foundation
import HelperLib
import os
import XCTest
@testable import mirroir_mcp

@MainActor
final class MenuBarLocalSetupTests: XCTestCase {

    private struct Refused: LocalizedError { var errorDescription: String? { "no room" } }

    /// The Mac the setup changes, held in memory.
    private struct Mac {
        var agent = false
        var installs = 0
        var refusesInstall = false
        var apps: [LocalApp: LocalAppStatus.State] = [.claudeCode: .notConnected]
        var refusesConnect = false
        var access = LocalAccess.custom
        var refusesAccess = false
    }

    private let mac = OSAllocatedUnfairLock(initialState: Mac())

    private func system(_ harness: ConsoleHarness) -> MenuBarSystem {
        let mac = mac
        var console = harness.dependencies()
        console.healthRetry = 0.01
        return MenuBarSystem(
            console: console, enrolment: { harness.read(\.enrolment) }, alarms: { _ in [] }, isPaused: { false },
            setPaused: { _ in }, setRelay: { _, _ in }, apps: { [] }, setAccess: { _, _ in }, revokeEveryApp: {},
            trust: { _ in }, viewerOn: { false }, viewerLink: { "" }, opensAtLogin: { false }, setOpensAtLogin: { _ in }, agentVersion: { nil },
            hasAgent: { mac.withLock { $0.agent } },
            installAgent: {
                try mac.withLock {
                    $0.installs += 1
                    if $0.refusesInstall { throw Refused() }
                    $0.agent = true
                }
            },
            localAccess: { mac.withLock { $0.access } },
            setLocalAccess: { access in
                try mac.withLock {
                    if $0.refusesAccess { throw Refused() }
                    $0.access = access
                }
            },
            phoneAppRules: { PhoneAppRules() }, setPhoneAppRule: { _, _ in }, localApps: {
                mac.withLock { state in
                    LocalApp.allCases.compactMap { app in state.apps[app].map { LocalAppStatus(app: app, state: $0) } }
                }
            },
            connectLocalApp: { app in
                try mac.withLock {
                    if $0.refusesConnect { throw Refused() }
                    $0.apps[app] = .connected
                }
            },
            localAppSettings: { "" }, newerVersion: { nil }, installUpdate: { _ in nil }, phoneApps: { [] }, connectPhone: {}, relayOffer: { nil }, notify: { _, _ in })
    }

    private func report(screen: Bool) -> RelayAgentHealth.Report {
        .init(answered: true, checks: [.init(name: "Accessibility", status: .ok, detail: "allowed"),
                                       .init(name: "Screen Recording", status: screen ? .ok : .fail, detail: "",
                                             fixURL: PermissionGuidance.Pane.screenRecording.url)])
    }

    private func wait(_ what: String, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(10)
        while !done() {
            guard Date() < end else { return XCTFail("timed out waiting for \(what)") }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    func testTheFirstRunInstallsWaitsForBothPermissionsThenShowsTheApps() async {
        let harness = ConsoleHarness()
        harness.set { $0.health = self.report(screen: false) }
        let session = MenuBarSession(system: system(harness))
        defer { session.stop() }
        let setup = session.beginLocalSetup()
        XCTAssertEqual(setup.step, .permissions)
        await wait("the agent's word") { setup.grants.map(\.isOn) == [true, false] }
        XCTAssertEqual(session.facts.missingGrant?.name, "Screen Recording")
        XCTAssertEqual(mac.withLock { $0.installs }, 1)
        harness.set { $0.health = self.report(screen: true) }
        await wait("the apps") { setup.step == .apps && setup.apps?.count == 1 }
        XCTAssertNil(session.facts.missingGrant)
        XCTAssertEqual(harness.read(\.newKeys), [], "nothing was paired")
    }

    func testAnotherAccessLevelAsksFirstWhileAnEndIsNotSaved() async throws {
        mac.withLock { $0.agent = true }
        let session = MenuBarSession(system: system(ConsoleHarness()))
        defer { session.stop() }
        session.refresh()
        let now = Date()
        let id = ShareID()
        let record = ShareRecord(Share(id: id, name: "Robin", createdAt: now, endsAt: now, links: []))
        let robin = SharedWith(id: id, name: "Robin", createdAt: now, endsAt: now, state: .endNotSaved(at: now), browser: nil,
                               admittedAt: nil, link: .none, waiting: nil, trouble: nil, figures: ShareFigures(record, at: now))
        session.set {
            $0.sharing.view = SharingView(list: SharingList(at: now, shares: [robin], ended: [], isUnreadable: false),
                                          signIns: [], browsers: [], page: nil)
        }
        var asked: [String] = []
        var work: (@MainActor () -> Void)?
        session.askRestart = { (asked, work) = ($0, $1) }
        let setup = session.beginLocalSetup()
        setup.choose(.everything)
        XCTAssertEqual(asked, ["Robin"])
        XCTAssertFalse(setup.isSavingAccess)
        XCTAssertEqual(mac.withLock { $0.access }, .custom, "nothing restarts before the answer")
        try XCTUnwrap(work)()
        await wait("the choice") { self.mac.withLock { $0.access } == .everything && !setup.isSavingAccess }
    }

    func testAMacThatIsSetUpGoesStraightToItsApps() async {
        mac.withLock { $0.agent = true }
        let session = MenuBarSession(system: system(ConsoleHarness()))
        defer { session.stop() }
        session.refresh()
        let setup = session.beginLocalSetup()
        XCTAssertEqual(setup.step, .apps)
        await wait("the apps") { setup.apps != nil }
        XCTAssertEqual(mac.withLock { $0.installs }, 0)
    }

    func testAFirstRunAsksWhatTheAppsMayDoAndLaterChangesNothing() async {
        mac.withLock { $0.access = .undecided }
        let session = MenuBarSession(system: system(ConsoleHarness()))
        defer { session.stop() }
        let setup = session.beginLocalSetup()
        XCTAssertEqual(setup.firstRun, [.permissions, .access, .apps])
        await wait("the question") { setup.step == .access }
        setup.decideLater()
        XCTAssertEqual(setup.step, .apps)
        XCTAssertEqual(mac.withLock { $0.access }, .undecided)
        session.endLocalSetup()
        session.refresh()
        XCTAssertEqual(session.beginLocalSetup().step, .access, "left for later, it is asked the next time")
    }

    func testAChoiceIsKeptOrSaysWhyNot() async {
        mac.withLock {
            $0.agent = true
            $0.access = .undecided
            $0.refusesAccess = true
        }
        let session = MenuBarSession(system: system(ConsoleHarness()))
        defer { session.stop() }
        session.refresh()
        let setup = session.beginLocalSetup()
        XCTAssertEqual(setup.firstRun, [], "one more app is no first run")
        setup.choose(.everything)
        XCTAssertTrue(session.isChangingAgent, "quit waits for the agent to start again")
        await wait("the problem") { setup.accessProblem == "no room" }
        XCTAssertEqual(setup.step, .access)
        mac.withLock { $0.refusesAccess = false }
        setup.choose(.everything)
        await wait("the apps") { setup.step == .apps }
        XCTAssertEqual(setup.access, .everything)
        setup.changeAccess()
        setup.choose(.lookOnly)
        await wait("the change") { mac.withLock { $0.access } == .lookOnly }
    }

    func testTheChoiceIsWrittenAndTheOwnersOwnRulesAreNeverReplaced() throws {
        let directory = NSTemporaryDirectory() + "local-access-" + UUID().uuidString
        let path = directory + "/permissions.json"
        defer { try? FileManager.default.removeItem(atPath: directory) }
        XCTAssertEqual(LocalAccess.current(path: path), .undecided)
        for choice in [LocalAccess.lookOnly, .everything, .lookOnly] {
            try choice.save(path: path)
            XCTAssertEqual(LocalAccess.current(path: path), choice)
            let config = try JSONDecoder().decode(PermissionConfig.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
            let policy = PermissionPolicy(skipPermissions: false, config: config, drivingSource: { nil }, callerSource: { nil })
            XCTAssertEqual(policy.checkTool("tap") == .allowed, choice == .everything)
            XCTAssertEqual(policy.checkTool("describe_screen"), .allowed)
        }
        for own in [#"{"allow":["tap"]}"#, #"{"allow":["*"],"deny":["tap"]}"#, "not json"] {
            try own.write(toFile: path, atomically: true, encoding: .utf8)
            XCTAssertEqual(LocalAccess.current(path: path), .custom, own)
            XCTAssertThrowsError(try LocalAccess.everything.save(path: path))
            XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), own)
        }
    }

    func testAnInstallThatFailsSaysWhyAndCanBeTriedAgain() async {
        mac.withLock { $0.refusesInstall = true }
        let session = MenuBarSession(system: system(ConsoleHarness()))
        defer { session.stop() }
        let setup = session.beginLocalSetup()
        await wait("the failure") { setup.failure == "no room" }
        mac.withLock { $0.refusesInstall = false }
        setup.start()
        await wait("the apps") { setup.step == .apps }
        XCTAssertNil(setup.failure)
    }

    func testConnectingAnAppShowsItsNewStateOrWhyNot() async {
        mac.withLock {
            $0.agent = true
            $0.refusesConnect = true
        }
        let session = MenuBarSession(system: system(ConsoleHarness()))
        defer { session.stop() }
        session.refresh()
        let setup = session.beginLocalSetup()
        setup.connect(.claudeCode)
        await wait("the problem") { setup.problems[.claudeCode] == "no room" }
        mac.withLock { $0.refusesConnect = false }
        setup.connect(.claudeCode)
        await wait("the connection") { setup.apps?.first?.state == .connected }
        XCTAssertNil(setup.problems[.claudeCode])
        XCTAssertEqual(setup.connected, [.claudeCode])
    }

    /// The menu goes on asking for the permissions once the window that asked for them is closed.
    func testAWindowClosedBeforeThePermissionsLeavesTheMenuToSayIt() async {
        let harness = ConsoleHarness()
        harness.set { $0.health = self.report(screen: false) }
        let session = MenuBarSession(system: system(harness))
        defer { session.stop() }
        let setup = session.beginLocalSetup()
        session.endLocalSetup()
        await wait("the install") { !setup.isInstalling }
        session.refresh()
        await wait("the menu") { session.facts.missingGrant != nil }
        XCTAssertEqual(MenuBarModel.notices(session.facts).map(\.button), [MenuBarText.openSettings])
        XCTAssertFalse(session.beginLocalSetup() === setup, "a new window starts from what is true now")
    }

    func testTheIPhoneIsShownWithoutTheRelay() async {
        mac.withLock { $0.agent = true }
        let session = MenuBarSession(system: system(ConsoleHarness()))
        defer { session.stop() }
        session.refresh()
        await wait("the iPhone") { session.facts.phone?.status == .ok }
    }

    func testUpdatingTheAgentWithoutTheRelayInstallsItAgain() async {
        mac.withLock { $0.agent = true }
        let session = MenuBarSession(system: system(ConsoleHarness()))
        defer { session.stop() }
        session.refresh()
        session.updateAgent()
        await wait("the update") { !session.facts.switching }
        XCTAssertEqual(mac.withLock { $0.installs }, 1)
    }

    func testTheAgentIsInstalledWithTheViewerAndAnExistingOneKeepsItsOptions() throws {
        let first = try LocalAgent.config(arguments: nil)
        XCTAssertTrue(first.viewer && first.start && first.relay == nil && first.publicMode == nil)
        XCTAssertEqual(first.port, ServeCommand.defaultPort)
        let kept = try LocalAgent.config(arguments: ["/x/mirroir serve", "serve", "--port", "9001"])
        XCTAssertEqual(kept.port, 9001)
        XCTAssertTrue(!kept.viewer && kept.start)
        XCTAssertThrowsError(try LocalAgent.config(arguments: ["/x/mirroir serve", "serve", "--by-hand"]))
    }
}
