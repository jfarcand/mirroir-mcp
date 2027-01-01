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
// ABOUTME: What the menu bar app's menu shows, as values: the facts it reads, the items it draws and the icon's state.
// ABOUTME: Pure: every fact comes in as an argument, and the AppKit layer only draws what this returns.

import Foundation

/// What the menu is built from, read once per refresh.
struct MenuBarFacts: Equatable, Sendable {
    /// The hostname of the enrolment; nil when this Mac is not paired.
    var hostname: String?
    /// The relay's site, the dashboard's address.
    var relayURL: String?
    /// Whether a background agent is installed: the apps of this Mac can use the iPhone.
    var hasAgent = false
    /// The iPhone as the agent sees it, read while the live panel does not say.
    var phone: RelayConsoleSnapshot.Row?
    /// Whether the agent is installed with the relay tunnel on.
    var relayOn = false
    /// The live panel's last frame; nil until the first one, and while the relay is off.
    var panel: RelayConsoleSnapshot?
    /// Why this Mac's pairing no longer works.
    enum PairingLoss: Equatable, Sendable {
        /// Someone revoked this Mac at the relay.
        case revoked
        /// The relay does not know this Mac's key, or the key cannot sign.
        case keyRefused
    }

    /// Set when only pairing again brings the relay back.
    var pairingLoss: PairingLoss?
    /// Whether a setup whose window was closed is not finished.
    var setupUnfinished = false
    /// Whether the background agent is older than this app.
    var agentOutdated = false
    /// The certificates this Mac did not order that hold the tunnel off.
    var alarms: [CertificateAlarm] = []
    var paused = false
    /// The apps with access and what each may do.
    var apps: [ConnectedApp] = []
    /// Which iPhone apps open, for every app that asks.
    var phoneAppRules = PhoneAppRules()
    /// What the apps of this Mac may do.
    var localAccess = LocalAccess.undecided
    /// The first of the agent's macOS grants that is off.
    var missingGrant: RelayConsoleSnapshot.Check?
    /// Whether the agent serves the live viewer.
    var viewerOn = false
    var opensAtLogin = false
    /// Whether the relay is being turned on or off now.
    var switching = false
    /// Whether the agent has just started and its relay still has time to connect.
    var starting = false
    /// A release newer than this app.
    var update: String?
    /// Whether it is being installed now.
    var updating = false
    /// A check for updates the person asked for.
    enum AskedCheck: Equatable, Sendable {
        case asking
        case answered(UpdateCheck.Answer)
    }

    /// Set from the click until the menu that shows its answer closes.
    var askedCheck: AskedCheck?
    /// Why the last action failed, until the next one.
    var failure: String?

    /// The relay as the live panel has it. While it starts, the report still is the one of the agent
    /// before, and a first attempt may fail: neither is a problem to act on.
    var relay: RelayConsoleSnapshot.Row? {
        guard let row = panel?.panel?.relay else { return nil }
        guard starting, row.status == .fail else { return row }
        return .init(status: .wait, detail: RelayConsoleText.tunnelConnecting, note: row.note)
    }
}

/// What a menu item or a notice's button does.
enum MenuBarAction: Equatable, Sendable {
    /// Set mirroir up on this Mac, or connect one more of its apps.
    case connectLocalApp
    case pair
    case pairAgain
    case setRelay(on: Bool)
    case updateAgent
    case copyAddress(String)
    case showRequest(code: String)
    case addApp
    case showPermissions(grantID: String?)
    case removeApp(grantID: String, name: String)
    case removeEveryApp
    case pause
    case resume
    case openURL(String)
    /// Open the live viewer, already connected.
    case watch
    case connectPhone
    case reviewCertificate
    case installUpdate(String)
    case checkForUpdates
    case setOpensAtLogin(Bool)
    case quit
}

/// One item of the menu, top to bottom.
enum MenuBarItem: Equatable, Sendable {
    /// Something that waits for the person, above everything else.
    struct Notice: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case request, problem }
        let kind: Kind
        let title: String
        let text: String
        let button: String
        let action: MenuBarAction
    }

    enum Tone: Equatable, Sendable { case plain, good, warning }

    case notice(Notice)
    /// The relay's row. `isOn` is nil when there is nothing to switch.
    case relay(detail: String, isOn: Bool?)
    case fact(name: String, value: String, tone: Tone)
    case command(title: String, subtitle: String?, key: String, action: MenuBarAction)
    /// A choice with a check mark.
    case toggle(title: String, isOn: Bool, action: MenuBarAction)
    /// One allowed application, with its submenu.
    case app(RelayConsoleSnapshot.Allowed, name: String, level: String?)
    case separator
}

/// The menu bar icon's state, most urgent first.
enum MenuBarIconState: Equatable, Sendable {
    case problem, request, off, paused, on
}

/// Builds the menu and picks the icon from the facts.
enum MenuBarModel {

    /// The icon for `facts`: what waits for the person wins over what is merely off.
    static func icon(_ facts: MenuBarFacts) -> MenuBarIconState {
        let notices = self.notices(facts)
        if notices.contains(where: { $0.kind == .problem }) { return .problem }
        guard facts.hasAgent else { return .off }
        if notices.contains(where: { $0.kind == .request }) { return .request }
        return facts.paused ? .paused : .on
    }

    /// Whether the icon carries the sign of a release that is ready to install.
    static func showsUpdate(_ facts: MenuBarFacts) -> Bool { facts.update != nil && !facts.updating }

    /// The menu for `facts`, top to bottom.
    static func items(_ facts: MenuBarFacts) -> [MenuBarItem] {
        var items = notices(facts).map(MenuBarItem.notice) + update(facts)
        let relay = MenuBarItem.relay(detail: relayDetail(facts), isOn: relaySwitch(facts))
        guard facts.hasAgent || facts.hostname != nil else { return items + appItems(facts) }
        guard let hostname = facts.hostname, facts.pairingLoss == nil else {
            return items + phone(facts) + ownItems(facts) + (facts.hasAgent ? [permissions] : []) + [.separator, relay, .separator] + appItems(facts)
        }
        items += [relay, .separator] + phone(facts)
        items += certificate(facts)
        if facts.panel?.panel?.listening == .busy {
            items.append(.fact(name: MenuBarText.requests, value: MenuBarText.requestsElsewhere, tone: .warning))
        }
        let address = RelayConsoleText.mcpURL(hostname: hostname)
        items += [.command(title: MenuBarText.copyAddress, subtitle: hostname, key: "c", action: .copyAddress(address)),
                  .separator]
        items += apps(facts) + [.separator]
        if let relayURL = facts.relayURL {
            items.append(.command(title: MenuBarText.dashboard, subtitle: nil, key: "", action: .openURL(relayURL)))
        }
        return items + ownItems(facts) + [.separator] + appItems(facts)
    }

    // MARK: - Parts

    /// What waits for the person. A problem that keeps everything off hides the ones it causes.
    static func notices(_ facts: MenuBarFacts) -> [MenuBarItem.Notice] {
        var notices: [MenuBarItem.Notice] = []
        if let failure = facts.failure {
            notices.append(.init(kind: .problem, title: MenuBarText.failed, text: failure,
                                 button: MenuBarText.copyDetails, action: .copyAddress(failure)))
        }
        guard facts.hasAgent || facts.hostname != nil else {
            return notices + [.init(kind: .request, title: MenuBarText.setUpTitle, text: MenuBarText.setUpText,
                                    button: MenuBarText.setUp, action: .connectLocalApp)]
        }
        if let loss = facts.pairingLoss {
            let revoked = loss == .revoked
            return notices + [.init(kind: .problem,
                                    title: revoked ? MenuBarText.revokedTitle : MenuBarText.keyRefusedTitle,
                                    text: revoked ? MenuBarText.revokedText : MenuBarText.keyRefusedText,
                                    button: MenuBarText.pairAgain, action: .pairAgain)]
        }
        if !facts.alarms.isEmpty {
            return notices + [.init(kind: .problem, title: MenuBarText.alarmTitle, text: MenuBarText.alarmText,
                                    button: MenuBarText.alarmButton, action: .reviewCertificate)]
        }
        if facts.setupUnfinished {
            return notices + [.init(kind: .request, title: MenuBarText.unfinishedTitle,
                                    text: MenuBarText.unfinishedText, button: MenuBarText.continueSetup, action: .pair)]
        }
        if facts.agentOutdated, !facts.switching {
            notices.append(.init(kind: .problem, title: MenuBarText.outdatedTitle, text: MenuBarText.outdatedText,
                                 button: MenuBarText.update, action: .updateAgent))
        }
        guard !facts.switching else { return notices }
        let requests = facts.relayOn ? facts.panel?.pending ?? [] : []
        notices += requests.map { request in
            .init(kind: .request, title: MenuBarText.asks(),
                  text: MenuBarText.asked(name: request.client, host: request.host, seconds: request.ageS),
                  button: MenuBarText.showCode, action: .showRequest(code: request.code))
        }
        if let grant = facts.missingGrant, let url = grant.fixURL {
            notices.append(.init(kind: .problem, title: MenuBarText.grantTitle, text: grant.detail,
                                 button: MenuBarText.openSettings, action: .openURL(url)))
        }
        guard facts.relayOn, let panel = facts.panel?.panel else { return notices }
        if let relay = facts.relay, relay.status == .fail {
            notices.append(.init(kind: .problem, title: MenuBarText.relayDownTitle, text: relay.detail,
                                 button: MenuBarText.restart, action: .setRelay(on: true)))
        }
        if panel.phone.status == .info {
            notices.append(.init(kind: .problem, title: MenuBarText.phoneTitle, text: MenuBarText.phoneText,
                                 button: MenuBarText.connectPhone, action: .connectPhone))
        }
        return notices
    }

    static func relayDetail(_ facts: MenuBarFacts) -> String {
        guard facts.hostname != nil else { return MenuBarText.offNotPaired }
        guard facts.pairingLoss == nil else { return MenuBarText.notPaired }
        if !facts.alarms.isEmpty { return MenuBarText.offUntilDecided }
        if facts.switching { return MenuBarText.switching }
        guard facts.relayOn else { return MenuBarText.off }
        if facts.paused { return MenuBarText.onPaused }
        guard let relay = facts.relay else { return RelayConsoleText.tunnelConnecting }
        switch relay.status {
        case .ok: return MenuBarText.on(relay.note ?? "")
        case .wait, .info: return relay.detail
        case .fail: return MenuBarText.notConnected
        }
    }

    /// The switch's position, nil when switching would do nothing: revoked, held off by an alarm, or
    /// already switching. On a Mac that is not paired it is off, and turning it on leads to pairing.
    static func relaySwitch(_ facts: MenuBarFacts) -> Bool? {
        guard facts.hostname != nil else { return facts.switching ? nil : false }
        guard facts.pairingLoss == nil, facts.alarms.isEmpty, !facts.switching else { return nil }
        return facts.relayOn
    }

    private static func phone(_ facts: MenuBarFacts) -> [MenuBarItem] {
        guard let phone = facts.panel?.panel?.phone ?? facts.phone else { return [] }
        return [.fact(name: MenuBarText.phone, value: phone.detail, tone: phone.status == .ok ? .good : .plain)]
    }

    private static func certificate(_ facts: MenuBarFacts) -> [MenuBarItem] {
        if !facts.alarms.isEmpty {
            return [.fact(name: MenuBarText.certificate, value: MenuBarText.notOrdered, tone: .warning)]
        }
        guard let row = facts.panel?.panel?.certificate else { return [] }
        let value = [row.detail, row.note].compactMap { $0 }.joined(separator: ", ")
        return [.fact(name: MenuBarText.certificate, value: value, tone: row.status == .fail ? .warning : .plain)]
    }

    private static let permissions = MenuBarItem.command(title: MenuBarText.permissions, subtitle: nil, key: ",",
                                                         action: .showPermissions(grantID: nil))

    private static func apps(_ facts: MenuBarFacts) -> [MenuBarItem] {
        let allowed = facts.panel?.allowed ?? []
        var items = allowed.map { app in
            let known = facts.apps.first { $0.id == app.id }
            // An agent older than the rules lets every app do everything: a level would not be true.
            return MenuBarItem.app(app, name: known?.name ?? app.client,
                                   level: facts.agentOutdated ? nil : known.map { level(of: $0, facts) })
        }
        items.append(.command(title: MenuBarText.addApp, subtitle: nil, key: "", action: .addApp))
        items.append(permissions)
        if !allowed.isEmpty {
            items.append(.command(title: MenuBarText.removeEvery, subtitle: nil, key: "", action: .removeEveryApp))
        }
        return items
    }

    /// The app that got its access through `request`: one of its name and site that was not among `known`.
    static func app(letInBy request: RelayConsoleSnapshot.Pending, known: Set<String>, _ facts: MenuBarFacts) -> ConnectedApp? {
        let grant = facts.panel?.allowed.first {
            !known.contains($0.id) && $0.client == request.client && $0.host == request.host
        }
        return grant.flatMap { grant in facts.apps.first { $0.id == grant.id } }
    }

    /// What `app` may do, with its last use when another app has the same name: two
    /// devices signed in to one service are told apart by it.
    static func level(of app: ConnectedApp, _ facts: MenuBarFacts) -> String {
        let level = MenuBarText.level(facts.agentOutdated ? .everything : app.access.rules.level)
        guard facts.apps.contains(where: { $0.id != app.id && $0.name == app.name }),
              let used = facts.panel?.allowed.first(where: { $0.id == app.id })?.renewed else { return level }
        return MenuBarText.level(level, lastUsed: used)
    }

    /// The items that need no relay: the viewer, the pause and the apps of this Mac.
    private static func ownItems(_ facts: MenuBarFacts) -> [MenuBarItem] {
        var items: [MenuBarItem] = []
        if facts.viewerOn {
            items.append(.command(title: MenuBarText.watch, subtitle: nil, key: "", action: .watch))
        }
        items.append(.command(title: facts.paused ? MenuBarText.resume : MenuBarText.pause, subtitle: nil, key: "p",
                              action: facts.paused ? .resume : .pause))
        items += [.separator,
                  .command(title: MenuBarText.connectLocalApp, subtitle: nil, key: "", action: .connectLocalApp)]
        return items
    }

    /// The newer release, right under what waits for the person.
    private static func update(_ facts: MenuBarFacts) -> [MenuBarItem] {
        guard let version = facts.update else { return [] }
        if facts.updating {
            return [.fact(name: MenuBarText.updating(version), value: MenuBarText.switching, tone: .plain), .separator]
        }
        return [.command(title: MenuBarText.updateApp(version), subtitle: MenuBarText.updateAppNote, key: "",
                         action: .installUpdate(version)), .separator]
    }

    /// Asking for updates, with the answer; nothing once one is known, which the top of the menu shows.
    private static func updateCheck(_ facts: MenuBarFacts) -> [MenuBarItem] {
        guard facts.update == nil else { return [] }
        switch facts.askedCheck {
        case .asking:
            return [.fact(name: MenuBarText.checkingForUpdates, value: MenuBarText.switching, tone: .plain)]
        case .answered(let answer):
            return [.command(title: MenuBarText.checkForUpdates, subtitle: MenuBarText.updateAnswer(answer), key: "",
                             action: .checkForUpdates)]
        case nil:
            return [.command(title: MenuBarText.checkForUpdates, subtitle: nil, key: "", action: .checkForUpdates)]
        }
    }

    /// The items about mirroir itself.
    private static func appItems(_ facts: MenuBarFacts) -> [MenuBarItem] {
        updateCheck(facts) +
        [.toggle(title: MenuBarText.openAtLogin, isOn: facts.opensAtLogin, action: .setOpensAtLogin(!facts.opensAtLogin)),
         .command(title: MenuBarText.quit, subtitle: nil, key: "q", action: .quit)]
    }
}
