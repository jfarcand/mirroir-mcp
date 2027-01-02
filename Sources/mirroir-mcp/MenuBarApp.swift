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
// ABOUTME: The menu bar app: the status item, its menu, the setup and approval windows, and what each click does.
// ABOUTME: The mirroir binary runs this when macOS opens it from mirroir.app; questions come before anything is removed.

import AppKit
import Combine
import SwiftUI

/// The menu bar app, for the life of the process.
@MainActor
final class MenuBarApp: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {

    private static let quitCheckNanoseconds: UInt64 = 200_000_000
    /// Between the menu and the screen's edges, when it opens without its icon.
    private static let menuMargin: CGFloat = 12

    private let session: MenuBarSession
    private let ask = MenuBarAsk()
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private var watch: AnyCancellable?
    private var setupWindow: NSWindow?
    private var localSetupWindow: NSWindow?
    private var requestWindow: NSWindow?
    private var permissionsWindow: NSWindow?
    /// Whether a notification is on its way. Requests that come meanwhile only show in the menu.
    private var notifying = false
    /// The same for sharing, and what came while one was on its way.
    private var notifyingSharing = false
    private var sharingTitles = MenuBarSharingModel.Titles()
    private lazy var sharingWindows = MenuBarSharingWindows(session: session, actions: .init(
        copy: session.system.console.copy, turnOnRelay: { [weak self] in self?.perform(.setRelay(on: true)) },
        confirm: { [weak self] in self?.confirm($0, $1, $2) ?? false }))

    private init(system: MenuBarSystem) {
        session = MenuBarSession(system: system)
        super.init()
    }

    /// Whether macOS opened this binary as the menu bar app: from its bundle, with no arguments.
    nonisolated static func isAppLaunch(bundleIdentifier: String?, arguments: [String]) -> Bool {
        bundleIdentifier == ServeAppBundle.Spec.menuBar.identifier && arguments.isEmpty
    }

    /// Run the app until quit.
    static func run() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let app = MenuBarApp(system: .live(appPath: Bundle.main.bundlePath))
        application.delegate = app
        // The application holds its delegate weakly.
        withExtendedLifetime(app) { application.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        session.onNewRequests = { [weak self] requests in self?.notify(requests) }
        // The facts are published before they are stored: the icon is drawn on the next turn.
        watch = session.$facts.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] facts in
            self?.drawIcon(facts)
        }
        session.sharing.onNewRequest = { [weak self] title in self?.notifySharing(title) }
        session.askRestart = { [weak self] names, work in
            // From the run loop: a question that runs inside a view's action would stop its updates.
            RunLoop.main.perform(inModes: [.default]) {
                MainActor.assumeIsolated {
                    if self?.confirm(MenuBarSharingText.restartQuestion(names), MenuBarSharingText.restartText,
                                     MenuBarSharingText.restartButton) == true { work() }
                }
            }
        }
        session.onPlanToPay = { [weak self] in self?.showPayment() }
        session.start()
        ask.start()
        drawIcon(session.facts)
        if !session.facts.hasAgent { showLocalSetup() }
    }

    /// Opening the app again, from Finder or Spotlight, shows its menu.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { DispatchQueue.main.async { [self] in showMenu() } }
        return false
    }

    /// Open the menu under its icon, or at the top right of the screen when macOS hides the icon,
    /// as it does once the menu bar is full.
    private func showMenu() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        if let button = item.button, button.window?.occlusionState.contains(.visible) == true {
            return button.performClick(nil)
        }
        guard let area = NSScreen.main?.visibleFrame else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: area.maxX - MenuBarMenu.width - Self.menuMargin,
                                                 y: area.maxY - Self.menuMargin), in: nil)
    }

    /// Quit waits for an agent that is being installed or started: stopped halfway, it would stay off.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard session.isChangingAgent else { return .terminateNow }
        Task { [session] in
            while session.isChangingAgent { try? await Task.sleep(nanoseconds: Self.quitCheckNanoseconds) }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        ask.stop()
        session.stop()
    }

    /// Tell of new requests, off the main thread: anyone who knows the address can open many.
    private func notify(_ requests: [RelayConsoleSnapshot.Pending]) {
        guard !notifying else { return }
        notifying = true
        let post = session.system.notify
        Task.detached { [weak self] in
            post(MenuBarText.asks(count: requests.count), MenuBarText.requestNotice)
            await self?.notified()
        }
    }

    private func notified() { notifying = false }

    /// Tell of who waits for the owner, one at a time.
    private func notifySharing(_ title: MenuBarSharingModel.Title) {
        sharingTitles.add(title)
        postNextTitle()
    }

    private func postNextTitle() {
        guard !notifyingSharing, let title = sharingTitles.next() else { return }
        notifyingSharing = true
        let post = session.system.notify
        Task.detached { [weak self] in
            post(title, MenuBarSharingText.openTheMenu)
            await self?.sharingNotified()
        }
    }

    private func sharingNotified() {
        notifyingSharing = false
        postNextTitle()
    }

    private func drawIcon(_ facts: MenuBarFacts) {
        guard let button = item.button else { return }
        let isDark = button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        button.image = MenuBarIcon.image(MenuBarModel.icon(facts), isDark: isDark)
    }

    // MARK: - The menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        session.refresh()
        MenuBarMenu.fill(menu, with: MenuBarModel.items(session.facts)) { [weak self] action in
            // The menu closes first: a window or a question opens over a menu that is gone.
            // From the run loop, not the main queue: a question runs inside this call, and the main
            // queue, which brings every new request, must go on meanwhile.
            RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated { self?.perform(action) } }
        }
    }

    private func perform(_ action: MenuBarAction) {
        guard MenuBarSharingModel.restartsAgent(action) else { return carryOut(action) }
        session.restarting { [weak self] in self?.carryOut(action) }
    }

    private func carryOut(_ action: MenuBarAction) {
        let system = session.system
        switch action {
        case .sharing(let action): sharingWindows.perform(action)
        case .connectLocalApp: showLocalSetup()
        case .pair: showSetup(pairsAgain: false)
        case .pairAgain: showSetup(pairsAgain: true)
        case .setRelay(let on): setRelay(on)
        case .updateAgent: session.updateAgent()
        case .copyAddress(let text): system.console.copy(text)
        case .showRequest(let code): showRequest(code)
        case .addApp: addApp()
        case .showPermissions(let grantID): showPermissions(grantID)
        case .removeApp(let grantID, let name): removeApp(grantID, name: name)
        case .removeEveryApp:
            guard confirm(MenuBarText.removeEveryQuestion, MenuBarText.removeEveryText) else { return }
            session.change { try system.revokeEveryApp() }
        case .pause: session.change { try system.setPaused(true) }
        case .resume: session.change { try system.setPaused(false) }
        case .openURL(let url): system.console.openURL(url)
        case .watch: system.console.openURL(system.viewerLink())
        case .connectPhone: system.connectPhone()
        case .reviewCertificate: reviewCertificate()
        case .installUpdate(let version):
            session.installUpdate(version) {
                AppUpdate.relaunch(appPath: Bundle.main.bundlePath) { NSApplication.shared.terminate(nil) }
            }
        case .setOpensAtLogin(let on): session.change { try system.setOpensAtLogin(on) }
        case .quit: NSApplication.shared.terminate(nil)
        }
    }

    /// Turn the relay on or off. A Mac that is not paired pairs first, one that never got its certificate
    /// agrees to the terms, and one whose relay is on only starts it again.
    private func setRelay(_ on: Bool) {
        guard session.facts.hostname != nil else { return askForOffer() }
        guard on, !session.facts.relayOn, let hostname = session.facts.hostname,
              session.system.console.certificate(hostname).state == nil else { return session.setRelay(on: on) }
        showSetup(pairsAgain: false)
    }

    private func removeApp(_ grantID: String, name: String) {
        guard confirm(MenuBarText.removeQuestion(name), MenuBarText.removeText) else { return }
        session.change { try session.system.console.revoke(grantID) }
    }

    private func addApp() {
        guard let hostname = session.facts.hostname else { return }
        let address = RelayConsoleText.mcpURL(hostname: hostname)
        let alert = NSAlert()
        alert.messageText = MenuBarText.addAppTitle
        alert.informativeText = MenuBarText.addAppText(address)
        alert.addButton(withTitle: MenuBarText.copyAddress)
        alert.addButton(withTitle: MenuBarText.done)
        if ask(alert) == .alertFirstButtonReturn { session.system.console.copy(address) }
    }

    private func reviewCertificate() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = MenuBarText.alarmQuestion
        alert.informativeText = MenuBarText.alarmDetails(session.facts.alarms)
        alert.addButton(withTitle: MenuBarText.alarmKeepOff)
        alert.addButton(withTitle: MenuBarText.alarmPairAgain)
        alert.addButton(withTitle: MenuBarText.alarmOrdered)
        switch ask(alert) {
        case .alertSecondButtonReturn: session.restarting { [weak self] in self?.showSetup(pairsAgain: true) }
        case .alertThirdButtonReturn: session.restarting { [weak self] in self?.session.trustAlarms() }
        default: return
        }
    }

    private func confirm(_ question: String, _ text: String, _ button: String = MenuBarText.removeButton) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = question
        alert.informativeText = text
        alert.addButton(withTitle: button).hasDestructiveAction = true
        alert.addButton(withTitle: MenuBarText.cancel)
        return ask(alert) == .alertFirstButtonReturn
    }

    private func ask(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApplication.shared.activate(ignoringOtherApps: true)
        return alert.runModal()
    }

    // MARK: - The windows

    private func showLocalSetup() {
        let isFirst = !session.facts.hasAgent
        let system = session.system
        let close: () -> Void = { [weak self] in self?.localSetupWindow?.close() }
        let view = MenuBarLocalSetupView(
            setup: session.beginLocalSetup(), open: system.console.openURL,
            copySettings: { [weak self] in
                self?.session.change { system.console.copy(try system.localAppSettings()) } ?? false
            },
            done: { [weak self] opensAtLogin in
                if opensAtLogin != self?.session.facts.opensAtLogin {
                    self?.session.change { try system.setOpensAtLogin(opensAtLogin) }
                }
                close()
            }, close: close, opensAtLogin: isFirst || session.facts.opensAtLogin)
        localSetupWindow = show(view, title: MenuBarText.windowTitle, in: localSetupWindow, size: MenuBarLocalSetupView.size)
    }

    /// Show what the relay offers: its plans when it sells some, and the invitation when it needs one.
    private func askForOffer() {
        setupWindow = show(MenuBarOfferWaitView(), title: MenuBarText.relayWindow, in: setupWindow)
        session.readOffer { [weak self] offer in self?.show(offer.firstStep, of: offer) }
    }

    private func show(_ step: RelayOffer.Step, of offer: RelayOffer) {
        switch step {
        case .invitation: showInvitation(offer)
        case .plans: showPlans(offer.plans)
        case .pair: showSetup(pairsAgain: false)
        }
    }

    private func showPlans(_ plans: [RelayPlan]) {
        let view = MenuBarPlansView(plans: plans, choose: { [weak self] plan in
            self?.showSetup(pairsAgain: false, plan: RelayPlanChoice(plan, among: plans))
        }, close: { [weak self] in self?.setupWindow?.close() })
        setupWindow = show(view, title: MenuBarText.relayWindow, in: setupWindow,
                           size: MenuBarPlansView.size(plans: plans.count))
    }

    /// The setup ended with its window closed, and the plan chosen for it is still to be paid.
    private func showPayment() {
        guard let choice = session.planChoice else { return }
        let (open, page) = (session.system.console.openURL, session.paymentPage)
        let close: () -> Void = { [weak self] in self?.setupWindow?.close() }
        let view = MenuBarPaymentView(choice: choice, stay: close, pay: {
            open(page)
            close()
        })
        setupWindow = show(view, title: MenuBarText.relayWindow, in: setupWindow)
    }

    private func showInvitation(_ offer: RelayOffer) {
        let open = session.system.console.openURL
        let close: () -> Void = { [weak self] in self?.setupWindow?.close() }
        let view = MenuBarRelayInvitationView(join: {
            open(RelayConsoleText.defaultRelayURL)
            close()
        }, pair: { [weak self] in self?.show(offer.afterInvitation, of: offer) }, close: close)
        setupWindow = show(view, title: MenuBarText.relayWindow, in: setupWindow)
    }

    private func showSetup(pairsAgain: Bool, plan: RelayPlanChoice? = nil) {
        session.beginSetup(pairsAgain: pairsAgain, plan: plan)
        let console = session.system.console
        let view = MenuBarSetupView(session: session, copy: console.copy, open: console.openURL,
                                    close: { [weak self] in self?.setupWindow?.close() })
        setupWindow = show(view, title: MenuBarText.relayWindow, in: setupWindow)
    }

    private func showRequest(_ code: String) {
        let view = MenuBarRequestView(session: session, code: code, copy: session.system.console.copy,
                                      close: { [weak self] in self?.requestWindow?.close() })
        requestWindow = show(view, title: MenuBarText.requestWindow, in: requestWindow,
                             size: MenuBarRequestView.size)
    }

    private func showPermissions(_ grantID: String?) {
        session.readPhoneApps()
        let view = MenuBarPermissionsView(session: session, selected: grantID, remove: { [weak self] app in
            // From the run loop: a question that runs inside a view's action would stop its updates.
            RunLoop.main.perform(inModes: [.default]) {
                MainActor.assumeIsolated { self?.removeApp(app.id, name: app.name) }
            }
        }, update: { [weak self] in self?.perform(.updateAgent) })
        permissionsWindow = show(view, title: MenuBarText.permissionsWindow, in: permissionsWindow,
                                 size: MenuBarPermissionsView.size)
    }

    private func show(_ view: some View, title: String, in existing: NSWindow?,
                      size: CGSize = MenuBarStyle.windowSize) -> NSWindow {
        MenuBarWindow.show(view, title: title, in: existing, size: size, delegate: self)
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === setupWindow { session.closeSetup() }
        if notification.object as? NSWindow === localSetupWindow { session.endLocalSetup() }
    }
}
