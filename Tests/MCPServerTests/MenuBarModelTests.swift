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
// ABOUTME: Tests for the menu bar app's rules: which notice, row and icon each state of the relay, phone and grants gives.
// ABOUTME: Also checks that a request's code never appears in the menu, only behind its "Show the code" button.

import Foundation
import XCTest
@testable import mirroir_mcp

final class MenuBarModelTests: XCTestCase {

    private let host = "k7m2.relay.mirroir.dev"

    private func panel(relay: RelayConsoleSnapshot.Row = .init(status: .ok, detail: "online", note: "relay.mirroir.dev"),
                       phone: RelayConsoleSnapshot.Row = .init(status: .ok, detail: "connected"),
                       pending: [RelayConsoleSnapshot.Pending] = [],
                       allowed: [RelayConsoleSnapshot.Allowed] = []) -> RelayConsoleSnapshot {
        var snapshot = RelayConsoleSnapshot(screen: .panel)
        snapshot.panel = .init(phone: phone, relay: relay,
                               certificate: .init(status: .ok, detail: "valid", note: "renews in 51 days"), listening: .on)
        snapshot.pending = pending
        snapshot.allowed = allowed
        return snapshot
    }

    private func running(_ panel: RelayConsoleSnapshot? = nil) -> MenuBarFacts {
        MenuBarFacts(hostname: host, relayURL: "https://relay.mirroir.dev", hasAgent: true, relayOn: true, panel: panel ?? self.panel())
    }

    private var claude: RelayConsoleSnapshot.Allowed {
        .init(id: "g1", client: "Claude", host: "claude.ai", since: "Dec 3", created: "Dec 3, 10:00",
              renewed: "Dec 28, 14:00", ends: "Mar 3, 10:00")
    }

    private var asking: RelayConsoleSnapshot.Pending {
        .init(client: "ChatGPT", host: "chatgpt.com", ageS: 12, code: "WDJB-MKLX", address: "203.0.113.7")
    }

    private var alarm: CertificateAlarm {
        CertificateAlarm(.init(id: "1", certSHA256: String(repeating: "a", count: 64),
                               pubkeySHA256: String(repeating: "b", count: 64), dnsNames: [host],
                               notBefore: Date(timeIntervalSince1970: 0), notAfter: Date(timeIntervalSince1970: 1)),
                         detectedAt: Date(timeIntervalSince1970: 2))
    }

    private func actions(_ facts: MenuBarFacts) -> [MenuBarAction] {
        MenuBarModel.items(facts).compactMap { item in
            switch item {
            case .command(_, _, _, let action), .toggle(_, _, let action): return action
            case .notice(let notice): return notice.action
            case .relay, .fact, .app, .separator: return nil
            }
        }
    }

    /// The report of the agent before, and a first attempt without an answer, are no problem yet.
    func testAStartingRelayConnectsAndOnlyAfterItsTimeIsItAProblem() {
        var facts = running(panel(relay: .init(status: .fail, detail: RelayConsoleText.tunnelHolderGone)))
        facts.starting = true
        XCTAssertEqual(MenuBarModel.notices(facts), [])
        XCTAssertEqual(MenuBarModel.relayDetail(facts), RelayConsoleText.tunnelConnecting)
        XCTAssertEqual(MenuBarModel.icon(facts), .on)
        facts.starting = false
        XCTAssertEqual(MenuBarModel.notices(facts).map(\.title), [MenuBarText.relayDownTitle])
        XCTAssertEqual(MenuBarModel.relayDetail(facts), MenuBarText.notConnected)
    }

    /// The window of a request names the app it let in, not one of the same name that had access before.
    func testARequestIsMatchedWithTheAppItLetIn() {
        let request = RelayConsoleSnapshot.Pending(client: "Claude", host: "claude.ai", ageS: 3, code: "WDJB-MKLX", address: "203.0.113.7")
        var facts = running(panel(allowed: [claude]))
        facts.apps = ["g1", "g2"].map {
            ConnectedApp(id: $0, selfName: "Claude", host: "claude.ai", isViewer: false, access: AppAccess(rules: .lookOnly))
        }
        XCTAssertNil(MenuBarModel.app(letInBy: request, known: ["g1"], facts))
        let second = RelayConsoleSnapshot.Allowed(id: "g2", client: "Claude", host: "claude.ai", since: "Dec 30",
                                                  created: "Dec 30, 15:34", renewed: "Dec 30, 15:34", ends: "Mar 30, 15:34")
        facts.panel = panel(allowed: [claude, second])
        XCTAssertEqual(MenuBarModel.app(letInBy: request, known: ["g1"], facts)?.id, "g2")
        XCTAssertNil(MenuBarModel.app(letInBy: request, known: ["g1", "g2"], facts))
    }

    func testARunningRelayHasNoNoticeAndShowsEveryRow() {
        let facts = running(panel(allowed: [claude]))
        let items = MenuBarModel.items(facts)
        XCTAssertEqual(MenuBarModel.icon(facts), .on)
        XCTAssertEqual(MenuBarModel.notices(facts), [])
        XCTAssertEqual(items.first, .relay(detail: "On, relay.mirroir.dev", isOn: true))
        XCTAssertTrue(items.contains(.fact(name: "iPhone", value: "connected", tone: .good)))
        XCTAssertTrue(items.contains(.fact(name: "Certificate", value: "valid, renews in 51 days", tone: .plain)))
        XCTAssertTrue(items.contains(.app(claude, name: claude.client, level: nil)))
        XCTAssertTrue(actions(facts).contains(.copyAddress("https://\(host)/mcp")))
        XCTAssertTrue(actions(facts).contains(.removeEveryApp))
    }

    func testAnAppShowsTheOwnersNameAndItsLevelUnlessTheAgentKnowsNoRules() {
        var facts = running(panel(allowed: [claude]))
        XCTAssertTrue(actions(facts).contains(.showPermissions(grantID: nil)), "the iPhone's apps have rules with no app connected")
        facts.apps = [ConnectedApp(id: claude.id, selfName: claude.client, host: claude.host, isViewer: false,
                                   access: AppAccess(name: "Marie", rules: .chosen))]
        XCTAssertTrue(MenuBarModel.items(facts).contains(.app(claude, name: "Marie", level: "Chosen by you")))
        XCTAssertTrue(actions(facts).contains(.showPermissions(grantID: nil)))
        facts.agentOutdated = true
        XCTAssertTrue(MenuBarModel.items(facts).contains(.app(claude, name: "Marie", level: nil)))
    }

    func testTwoAppsOfOneNameAreToldApartByTheirLastUse() {
        let other = RelayConsoleSnapshot.Allowed(id: "g2", client: "Claude", host: "claude.ai", since: "Dec 4",
                                                 created: "Dec 4, 10:00", renewed: "Dec 29, 08:33", ends: "Mar 4, 10:00")
        var facts = running(panel(allowed: [claude, other]))
        facts.apps = [claude, other].map {
            ConnectedApp(id: $0.id, selfName: $0.client, host: $0.host, isViewer: false,
                         access: AppAccess(rules: .everything))
        }
        let items = MenuBarModel.items(facts)
        XCTAssertTrue(items.contains(.app(claude, name: "Claude", level: "Everything, last used Dec 28, 14:00")))
        XCTAssertTrue(items.contains(.app(other, name: "Claude", level: "Everything, last used Dec 29, 08:33")))
        facts.apps[1].access.name = "Claude on my phone"
        XCTAssertTrue(MenuBarModel.items(facts).contains(.app(claude, name: "Claude", level: "Everything")))
    }

    @MainActor
    func testATypedNameIsTrimmedAndKeepsTheRulesAndAnEmptyOneGivesTheAppsOwnNameBack() {
        let app = ConnectedApp(id: "g1", selfName: "Claude", host: "claude.ai", isViewer: false,
                               access: AppAccess(name: "Marie", rules: .lookOnly))
        func typed(_ text: String) -> AppAccess { MenuBarAppAccessView.access(of: app, named: text) }
        XCTAssertEqual(typed(" Claude on my Mac "), AppAccess(name: "Claude on my Mac", rules: .lookOnly))
        XCTAssertEqual(typed("  "), AppAccess(rules: .lookOnly))
        XCTAssertEqual(typed("Claude"), AppAccess(rules: .lookOnly))
        XCTAssertEqual(typed(String(repeating: "a", count: 60)).name?.count, 40)
    }

    func testAnAppIsAddedToDifferFromTheOthersAndOnlyOnce() {
        let closed = MenuBarAppList.adding(" Mail ", to: [], otherApps: true)
        XCTAssertEqual(closed, [.init("Mail", opens: false)])
        XCTAssertEqual(MenuBarAppList.adding("Notes", to: [], otherApps: false), [.init("Notes", opens: true)])
        for name in ["", "  ", "mail", "App Store"] {
            XCTAssertNil(MenuBarAppList.adding(name, to: closed ?? [], otherApps: true), name)
        }
    }

    func testANewerReleaseIsOneRowThatCannotBeClickedTwice() {
        var facts = running()
        XCTAssertFalse(actions(facts).contains(.installUpdate("9.1.0")))
        facts.update = "9.1.0"
        XCTAssertTrue(actions(facts).contains(.installUpdate("9.1.0")))
        facts.updating = true
        XCTAssertFalse(actions(facts).contains(.installUpdate("9.1.0")))
        XCTAssertTrue(MenuBarModel.items(facts).contains(
            .fact(name: MenuBarText.updating("9.1.0"), value: MenuBarText.switching, tone: .plain)))
    }

    func testAReadyReleaseIsSaidAtTheTopUnderWhatWaitsForThePerson() {
        var facts = running()
        facts.update = "9.1.0"
        guard case .command(_, _, _, .installUpdate("9.1.0"))? = MenuBarModel.items(facts).first else {
            return XCTFail("the release is not first")
        }
        facts.panel = panel(pending: [asking])
        let items = MenuBarModel.items(facts)
        guard case .notice? = items.first, case .command(_, _, _, .installUpdate)? = items.dropFirst().first else {
            return XCTFail("a request comes first, then the release")
        }
    }

    func testTheIconCarriesTheSignOfAReadyReleaseUntilItInstalls() {
        var facts = running()
        XCTAssertFalse(MenuBarModel.showsUpdate(facts))
        facts.update = "9.1.0"
        XCTAssertTrue(MenuBarModel.showsUpdate(facts))
        XCTAssertEqual(MenuBarModel.icon(facts), .on, "a release is no problem")
        facts.updating = true
        XCTAssertFalse(MenuBarModel.showsUpdate(facts))
    }

    @MainActor
    func testTheSignChangesTheIconAndGivesWayToARequestAndAProblem() {
        for state in [MenuBarIconState.on, .off, .paused] {
            let plain = MenuBarIcon.image(state, isDark: false)
            let signed = MenuBarIcon.image(state, hasUpdate: true, isDark: false)
            XCTAssertTrue(signed.isTemplate, "macOS tints it in a light and a dark menu bar")
            XCTAssertNotEqual(plain.tiffRepresentation, signed.tiffRepresentation)
            XCTAssertTrue(signed.accessibilityDescription?.hasSuffix("an update is ready") == true)
        }
        for state in [MenuBarIconState.request, .problem] {
            let signed = MenuBarIcon.image(state, hasUpdate: true, isDark: false)
            XCTAssertEqual(signed.tiffRepresentation, MenuBarIcon.image(state, isDark: false).tiffRepresentation)
            XCTAssertEqual(signed.accessibilityDescription, MenuBarIcon.description(state))
        }
    }

    func testCheckForUpdatesShowsItsAnswerAndGivesWayToTheRelease() {
        var facts = running()
        func item(_ subtitle: String?) -> MenuBarItem {
            .command(title: MenuBarText.checkForUpdates, subtitle: subtitle, key: "", action: .checkForUpdates)
        }
        XCTAssertTrue(MenuBarModel.items(facts).contains(item(nil)))
        facts.askedCheck = .asking
        XCTAssertFalse(actions(facts).contains(.checkForUpdates), "one check at a time")
        for answer in [UpdateCheck.Answer.latest("9.0.0"), .unreachable, .off] {
            facts.askedCheck = .answered(answer)
            XCTAssertTrue(MenuBarModel.items(facts).contains(item(MenuBarText.updateAnswer(answer))))
        }
        facts.askedCheck = .answered(.newer("9.1.0"))
        facts.update = "9.1.0"
        XCTAssertFalse(actions(facts).contains(.checkForUpdates))
        XCTAssertTrue(actions(facts).contains(.installUpdate("9.1.0")))
    }

    @MainActor
    func testTheDrawnRowsMoveWithTheNativeOnesWhenAnItemIsChecked() {
        func leading(checked: Bool) -> CGFloat {
            MenuBarMenu.leading(of: [.separator, .toggle(title: MenuBarText.openAtLogin, isOn: checked, action: .quit)])
        }
        XCTAssertEqual(leading(checked: false), MenuBarMenu.margin)
        XCTAssertGreaterThan(leading(checked: true), MenuBarMenu.margin)
    }

    func testRemoveEveryAppIsAbsentWhenNoAppHasAccess() {
        XCTAssertFalse(actions(running()).contains(.removeEveryApp))
    }

    func testARequestIsShownFirstWithoutItsCodeInTheText() throws {
        let facts = running(panel(pending: [asking]))
        guard case .notice(let notice)? = MenuBarModel.items(facts).first else { return XCTFail("no notice first") }
        XCTAssertEqual(MenuBarModel.icon(facts), .request)
        XCTAssertEqual(notice.action, .showRequest(code: "WDJB-MKLX"))
        XCTAssertFalse(notice.title.contains("ChatGPT"), "a name nobody checked is not said as a fact")
        XCTAssertFalse((notice.title + notice.text + notice.button).contains("WDJB"))
    }

    func testAMacWithNoAgentOffersOnlyItsSetup() {
        let facts = MenuBarFacts()
        XCTAssertEqual(MenuBarModel.icon(facts), .off)
        XCTAssertEqual(actions(facts), [.connectLocalApp, .checkForUpdates, .setOpensAtLogin(true), .quit])
    }

    func testWithoutTheRelayTheMenuServesThisMacAndAsksNothing() {
        let phone = RelayConsoleSnapshot.Row(status: .ok, detail: "connected")
        var facts = MenuBarFacts(hasAgent: true, phone: phone, viewerOn: true)
        XCTAssertEqual(MenuBarModel.icon(facts), .on)
        XCTAssertEqual(MenuBarModel.notices(facts), [])
        XCTAssertEqual(MenuBarModel.items(facts).first, .fact(name: "iPhone", value: "connected", tone: .good))
        XCTAssertTrue(MenuBarModel.items(facts).contains(.relay(detail: MenuBarText.offNotPaired, isOn: false)))
        XCTAssertEqual(actions(facts), [.watch, .pause, .connectLocalApp, .showPermissions(grantID: nil),
                                        .checkForUpdates, .setOpensAtLogin(true), .quit])
        facts.paused = true
        XCTAssertEqual(MenuBarModel.icon(facts), .paused)
    }

    func testWithoutTheRelayAMissingPermissionAndAnOlderAgentAreStillSaid() {
        var facts = MenuBarFacts(hasAgent: true)
        facts.missingGrant = .init(name: "Screen Recording", status: .fail, detail: "off", fixURL: "x-apple:pane")
        facts.agentOutdated = true
        XCTAssertEqual(MenuBarModel.icon(facts), .problem)
        XCTAssertEqual(MenuBarModel.notices(facts).map(\.action), [.updateAgent, .openURL("x-apple:pane")])
    }

    func testAnIPhoneThatIsAwayIsNoProblemWhenOnlyThisMacUsesIt() {
        let facts = MenuBarFacts(hasAgent: true, phone: .init(status: .info, detail: "not connected"))
        XCTAssertEqual(MenuBarModel.icon(facts), .on)
        XCTAssertEqual(MenuBarModel.notices(facts), [])
    }

    func testARevokedMacOffersOnlyToPairAgain() {
        var facts = running()
        facts.pairingLoss = .revoked
        XCTAssertEqual(MenuBarModel.icon(facts), .problem)
        XCTAssertEqual(MenuBarModel.notices(facts).map(\.action), [.pairAgain])
        XCTAssertNil(MenuBarModel.relaySwitch(facts))
        XCTAssertFalse(actions(facts).contains(.copyAddress("https://\(host)/mcp")))
    }

    func testAKeyTheRelayRefusesOffersToPairAgainWithoutSayingRevoked() {
        var facts = running()
        facts.pairingLoss = .keyRefused
        XCTAssertEqual(MenuBarModel.notices(facts).map(\.action), [.pairAgain])
        XCTAssertEqual(MenuBarModel.notices(facts).first?.title, MenuBarText.keyRefusedTitle)
    }

    func testAnUnfinishedSetupAndAnOlderAgentEachOfferTheirWayOn() {
        var facts = running()
        facts.agentOutdated = true
        XCTAssertEqual(MenuBarModel.notices(facts).map(\.action), [.updateAgent])
        facts.setupUnfinished = true
        XCTAssertEqual(MenuBarModel.notices(facts).map(\.action), [.pair])
    }

    func testAnUnknownCertificateTakesTheSwitchAwayAndHidesWhatItCauses() {
        var facts = running(panel(relay: .init(status: .fail, detail: "tunnel stopped")))
        facts.alarms = [alarm]
        XCTAssertEqual(MenuBarModel.icon(facts), .problem)
        XCTAssertEqual(MenuBarModel.notices(facts).map(\.action), [.reviewCertificate])
        XCTAssertNil(MenuBarModel.relaySwitch(facts))
        XCTAssertTrue(MenuBarModel.items(facts).contains(
            .fact(name: "Certificate", value: MenuBarText.notOrdered, tone: .warning)))
    }

    func testARelayThatIsOffKeepsItsSwitchAndAsksNothing() {
        let facts = MenuBarFacts(hostname: host, hasAgent: true, relayOn: false)
        XCTAssertEqual(MenuBarModel.icon(facts), .on, "the apps of this Mac go on using the iPhone")
        XCTAssertEqual(MenuBarModel.relaySwitch(facts), false)
        XCTAssertEqual(MenuBarModel.notices(facts), [])
    }

    func testAPausedPhoneOffersResume() {
        var facts = running()
        facts.paused = true
        XCTAssertEqual(MenuBarModel.icon(facts), .paused)
        XCTAssertTrue(actions(facts).contains(.resume))
        XCTAssertFalse(actions(facts).contains(.pause))
    }

    func testEachProblemHasItsOwnButton() {
        var facts = running(panel(relay: .init(status: .fail, detail: "lost the relay"),
                                  phone: .init(status: .info, detail: "not connected")))
        facts.missingGrant = .init(name: "Screen Recording", status: .fail, detail: "off", fixURL: "x-apple:pane")
        XCTAssertEqual(MenuBarModel.notices(facts).map(\.action),
                       [.openURL("x-apple:pane"), .setRelay(on: true), .connectPhone])
    }

    func testSwitchingShowsNoSwitchAndNoProblemOfTheMoment() {
        var facts = running(panel(relay: .init(status: .fail, detail: "gone")))
        facts.switching = true
        XCTAssertNil(MenuBarModel.relaySwitch(facts))
        XCTAssertEqual(MenuBarModel.notices(facts), [])
    }

    func testAnotherWindowHoldingTheRequestsIsSaid() {
        var elsewhere = panel()
        elsewhere.panel = .init(phone: .init(status: .ok, detail: "connected"), relay: .init(status: .ok, detail: "online"),
                                certificate: .init(status: .ok, detail: "valid"), listening: .busy)
        let row = MenuBarItem.fact(name: "Requests", value: MenuBarText.requestsElsewhere, tone: .warning)
        XCTAssertTrue(MenuBarModel.items(running(elsewhere)).contains(row))
        XCTAssertFalse(MenuBarModel.items(running()).contains(row))
    }

    func testTheTermsNameTheAuthorityTheyComeFrom() {
        XCTAssertEqual(MenuBarText.authority(termsURL: "https://letsencrypt.org/documents/LE-SA.pdf"), "Let’s Encrypt")
        XCTAssertEqual(MenuBarText.authority(termsURL: "https://ca.example.com/terms"), "ca.example.com")
        XCTAssertEqual(MenuBarText.authority(termsURL: "https://notletsencrypt.org/terms"), "notletsencrypt.org")
    }

    func testAFailedActionSaysWhy() {
        var facts = running()
        facts.failure = "disk full"
        XCTAssertEqual(MenuBarModel.notices(facts).first?.text, "disk full")
        XCTAssertEqual(MenuBarModel.icon(facts), .problem)
    }

    func testEveryIconStateDrawsAndSaysWhatItMeans() {
        let states: [MenuBarIconState] = [.on, .off, .paused, .request, .problem]
        XCTAssertEqual(Set(states.map(MenuBarIcon.description)).count, states.count)
        let drawn = states.compactMap { MenuBarIcon.image($0, isDark: false).tiffRepresentation }
        XCTAssertEqual(Set(drawn).count, states.count)
    }
}
