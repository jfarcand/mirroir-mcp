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
// ABOUTME: The menu bar app's state: runs RelayConsole while the relay is on or being set up, and refreshes the menu's facts.
// ABOUTME: Everything that blocks runs off the main thread; the facts are read and changed on it.

import AppKit
import Foundation
import HelperLib

/// The menu bar app's session, from launch to quit.
///
/// Lifecycle: `start()` reads the facts every `refreshInterval` and runs a `RelayConsole` whenever this
/// Mac is paired and its relay is on. `beginSetup` runs one that walks through the setup window instead.
@MainActor
final class MenuBarSession: ObservableObject {

    static let refreshInterval: TimeInterval = 2
    /// Seconds between two reads of the agent's macOS grants.
    nonisolated static let grantInterval: TimeInterval = 300
    /// The same while one is off, so turning it on clears the notice soon.
    nonisolated static let missingGrantInterval: TimeInterval = 30

    /// Seconds between two asks for the iPhone while no live panel says.
    nonisolated static let phoneInterval: TimeInterval = 5

    let system: MenuBarSystem
    /// Seconds a started agent has to connect its relay before the menu says that it did not: one attempt
    /// without an answer takes 10, and the next follows at once.
    private let startWait: TimeInterval
    /// When the agent was last started, by this app or with it at login.
    private var startedAt: Date?
    @Published private(set) var facts = MenuBarFacts()
    /// The setup's last frame; nil when no setup runs.
    @Published private(set) var setup: RelayConsoleSnapshot?
    /// The iPhone apps macOS knows; empty until `readPhoneApps` has them.
    @Published private(set) var phoneApps: [PhoneApp] = []
    /// What was chosen for each waiting request, by its code.
    @Published private var choices: [String: Choice] = [:]
    /// One at a time, so the last click is the last the agent hears.
    private let choiceQueue = DispatchQueue(label: "mirroir.menubar.choices")
    /// How long a choice shows before the agent repeats it; after that the agent's own word shows.
    private static let choiceWait: TimeInterval = 3

    /// A choice sent to the agent, which has not repeated it yet.
    private struct Choice {
        let rules: CallerRules
        let at: Date
    }
    /// Called with the requests that started to wait since the last frame.
    var onNewRequests: (([RelayConsoleSnapshot.Pending]) -> Void)?

    private var display: MenuBarDisplay?
    private var console: RelayConsole?
    /// Tells a frame of the console that runs now from a late one of the console before it.
    private var generation = 0
    /// Whether the console that runs is still setting this Mac up.
    private var settingUp = false
    private var setupOpen = false
    /// The setup console's last frame, kept while its window is closed.
    private var lastSetupFrame: RelayConsoleSnapshot?
    private var timer: Timer?
    private var grantReads: Task<Void, Never>?
    private var phoneReads: Task<Void, Never>?
    var updateReads: Task<Void, Never>?
    var offerRead: Task<Void, Never>?
    /// The paid plan chosen before this Mac paired, until its payment page is opened or turned down.
    @Published var planChoice: RelayPlanChoice?
    /// Called when this Mac is set up, its window is closed, and `planChoice` is still to be paid.
    var onPlanToPay: (() -> Void)?
    /// The window that sets this Mac up, while it is open. It asks for the grants itself.
    private var localSetup: MenuBarLocalSetup?
    private var localSetupOpen = false
    private var seenCodes: Set<String> = []
    /// Asks the owner before a restart that would bring back the people named, then does the work if they agree.
    var askRestart: ((_ names: [String], _ work: @escaping @MainActor () -> Void) -> Void)?
    /// Who the iPhone is shared with: followed from `start` to `stop`, whatever the relay and the console do.
    let sharing: MenuBarSharing

    init(system: MenuBarSystem, startWait: TimeInterval = 20) {
        self.system = system
        self.startWait = startWait
        sharing = MenuBarSharing(directory: system.console.sharing, retryDelay: Self.refreshInterval)
        sharing.onChange = { [weak self] facts in self?.set { $0.sharing = facts } }
    }

    func start() {
        startedAt = Date()
        refresh()
        sharing.start()
        // Before the Permissions window needs them: reading them takes seconds.
        readPhoneApps()
        readUpdates()
        let timer = Timer(timeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        // The common modes: it goes on while the menu or a question is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        grantReads?.cancel()
        phoneReads?.cancel()
        updateReads?.cancel()
        offerRead?.cancel()
        localSetup?.stop()
        sharing.stop()
        endConsole()
    }

    // MARK: - Facts

    /// Read what other processes may have changed, and start or end the console to match.
    func refresh() {
        if !localSetupOpen, let setup = localSetup, !setup.isChangingAgent {
            setup.stop()
            localSetup = nil
        }
        let enrolment = system.enrolment()
        var next = facts
        next.hostname = enrolment?.deviceHostname
        next.relayURL = enrolment?.relayURL
        next.hasAgent = system.hasAgent()
        next.relayOn = system.console.agentInstalled()
        next.alarms = enrolment.map { system.alarms($0.deviceHostname) } ?? []
        next.pairingLoss = next.relayOn
            ? enrolment.flatMap { MenuBarSystem.pairingLoss(system.console.tunnel().state, enrolledAt: $0.enrolledAt) }
            : nil
        next.starting = startedAt.map { Date().timeIntervalSince($0) < startWait } ?? false
        next.setupUnfinished = settingUp && !setupOpen
        next.agentOutdated = Self.isOlder(system.agentVersion(), than: MirroirVersion.current)
        next.paused = system.isPaused()
        // Files that cannot be read show no app rather than a level that may not hold.
        next.apps = (try? system.apps()) ?? []
        next.phoneAppRules = system.phoneAppRules()
        next.localAccess = system.localAccess()
        next.viewerOn = system.viewerOn()
        next.opensAtLogin = system.opensAtLogin()
        let live = next.hostname != nil && next.relayOn && !next.switching
        if !settingUp {
            if live, display == nil { runConsole(pairsAgain: false) }
            if !live, display != nil { endConsole() }
        }
        if !live { next.panel = nil }
        let answers = next.hasAgent && !next.switching
        if !answers || live { next.phone = nil }
        if next != facts { facts = next }
        readGrants(while: answers && localSetup == nil)
        readPhone(while: answers && !live)
    }

    /// Whether `installed` is a lower version than `current`; not when there is none.
    nonisolated static func isOlder(_ installed: String?, than current: String) -> Bool {
        installed.map { $0.compare(current, options: .numeric) == .orderedAscending } ?? false
    }

    /// Ask the agent for the iPhone, which the live panel does by itself: off the main thread.
    private func readPhone(while wanted: Bool) {
        guard wanted else {
            phoneReads?.cancel()
            phoneReads = nil
            return
        }
        guard phoneReads == nil else { return }
        let ask = system.console.agentPhone
        phoneReads = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                let row = ask()
                guard !Task.isCancelled else { return }
                await self?.set { if $0.phone != row { $0.phone = row } }
                try? await Task.sleep(nanoseconds: UInt64(Self.phoneInterval * 1_000_000_000))
            }
        }
    }

    /// Ask the agent for its grants while there is one, at once and then after each interval: a slow
    /// question, off the main thread.
    private func readGrants(while wanted: Bool) {
        guard wanted else {
            grantReads?.cancel()
            grantReads = nil
            if localSetup == nil, facts.missingGrant != nil { facts.missingGrant = nil }
            return
        }
        guard grantReads == nil else { return }
        let ask = system.console.agentHealth
        grantReads = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                let missing = MenuBarSystem.missingGrant(in: ask())
                guard !Task.isCancelled else { return }
                await self?.set { $0.missingGrant = missing }
                let wait = missing == nil ? Self.grantInterval : Self.missingGrantInterval
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }
    }

    func set(_ change: (inout MenuBarFacts) -> Void) { change(&facts) }

    /// Do `work`, which restarts the agent. The agent alone remembers an end that is on no disk, so the owner is asked first.
    func restarting(_ work: @escaping @MainActor () -> Void) {
        let unsaved = facts.sharing.unsaved.map(\.name)
        if unsaved.isEmpty { work() } else { askRestart?(unsaved, work) }
    }

    // MARK: - The console

    private func runConsole(pairsAgain: Bool) {
        generation += 1
        let mine = generation
        let display = MenuBarDisplay { [weak self] frame in
            Task { @MainActor in self?.take(frame, from: mine) }
        }
        self.display = display
        let console = RelayConsole(dependencies: system.console, pairsAgain: pairsAgain)
        self.console = console
        let thread = Thread {
            _ = console.run(on: display)
        }
        thread.name = "mirroir.menubar.console"
        thread.start()
    }

    private func endConsole() {
        display?.send(.quit)
        display = nil
        console = nil
        generation += 1
    }

    private func take(_ frame: RelayConsoleSnapshot, from console: Int) {
        guard console == generation else { return }
        if setupOpen, frame != setup { setup = frame }
        if settingUp {
            lastSetupFrame = frame
            if frame.screen == .panel || frame.screen == .connect {
                // The setup is over. With its window closed, the live console starts from the panel.
                settingUp = false
                if !setupOpen {
                    restartConsole()
                    if planChoice != nil { onPlanToPay?() }
                    return
                }
            }
        }
        guard frame.screen == .panel || frame.screen == .connect else { return }
        if frame != facts.panel { facts.panel = frame }
        let codes = Set(frame.pending.map(\.code))
        let new = frame.pending.filter { !seenCodes.contains($0.code) }
        if !new.isEmpty { onNewRequests?(new) }
        seenCodes = codes
        for (code, choice) in choices {
            let confirmed = self.console?.rules(ofRequest: code) == choice.rules
            let late = Date().timeIntervalSince(choice.at) >= Self.choiceWait
            if confirmed || late || !codes.contains(code) { choices[code] = nil }
        }
    }

    // MARK: - Setup

    /// Set mirroir up on this Mac, from the permissions unless they are known to be on.
    func beginLocalSetup() -> MenuBarLocalSetup {
        localSetupOpen = true
        if let localSetup { return localSetup }
        let setup = MenuBarLocalSetup(system: system, step: facts.hasAgent && facts.missingGrant == nil ? .apps : .permissions,
                                      restarting: { [weak self] in self?.restarting($0) }) {
            [weak self] report in self?.set { $0.missingGrant = MenuBarSystem.missingGrant(in: report) }
        }
        localSetup = setup
        setup.start()
        refresh()
        return setup
    }

    /// The window that sets this Mac up was closed. An install that began goes on; `refresh` sees its end.
    func endLocalSetup() {
        localSetupOpen = false
        refresh()
    }

    /// Walk through the setup, pairing again with a new key when `pairsAgain`. `plan` is what was
    /// chosen for it; a setup that goes on keeps its own.
    func beginSetup(pairsAgain: Bool, plan: RelayPlanChoice? = nil) {
        setupOpen = true
        if settingUp, !pairsAgain {
            setup = lastSetupFrame
            return
        }
        endConsole()
        settingUp = true
        planChoice = plan
        setup = nil
        lastSetupFrame = nil
        runConsole(pairsAgain: pairsAgain)
    }

    /// The window was closed. A setup the person has not agreed to yet ends; an install goes on.
    func closeSetup() {
        offerRead?.cancel()
        let screen = setup?.screen
        setupOpen = false
        setup = nil
        switch screen {
        case .panel, .guests: planChoice = nil
        case .start where settingUp: refresh()
        case .start, .connect, .checks, .pair, .confirm, .terms, nil:
            settingUp = false
            planChoice = nil
            restartConsole()
        }
    }

    /// End the console that runs; `refresh` starts the live one when this Mac has a relay to show.
    private func restartConsole() {
        endConsole()
        refresh()
    }

    /// Whether the agent is being installed or started now: quitting would leave it stopped.
    var isChangingAgent: Bool {
        facts.switching || facts.updating || localSetup?.isChangingAgent == true || (settingUp && lastSetupFrame?.screen == .start && lastSetupFrame?.start?.agent.status == .wait)
    }

    /// Pass what was clicked in the setup window to the console.
    func send(_ action: RelayConsoleAction) { display?.send(action) }

    /// Refuse the waiting request whose code is `code`.
    func refuse(code: String) {
        guard let console else { return }
        Task.detached { [weak self] in
            if !console.refuse(code: code) { await self?.set { $0.failure = RelayConsoleText.refuseNotSent } }
        }
    }

    /// What the app of the waiting request that shows `code` may do once allowed; nil when the
    /// agent is too old to be told.
    func rules(ofRequest code: String) -> CallerRules? { choices[code]?.rules ?? console?.rules(ofRequest: code) }

    /// Choose what the app of the waiting request that shows `code` may do once allowed.
    func choose(_ rules: CallerRules, code: String) {
        guard let console else { return }
        choices[code] = Choice(rules: rules, at: Date())
        choiceQueue.async { [weak self] in
            guard !console.choose(rules, code: code) else { return }
            Task { await self?.choiceFailed(code) }
        }
    }

    private func choiceFailed(_ code: String) {
        choices[code] = nil
        facts.failure = MenuBarText.choiceNotSent
    }

    // MARK: - Changes

    /// Let the app of `grantID` do what `access` says from its next action on.
    func setAccess(_ access: AppAccess, for grantID: String) {
        change { try system.setAccess(access, grantID) }
    }

    /// Let `app` of the iPhone open, open once the owner says so, or stay closed, for every app that asks.
    func setPhoneAppRule(_ rule: PhoneAppRules.Rule, for app: String) {
        change { try system.setPhoneAppRule(app, rule) }
    }

    /// Read the iPhone apps macOS knows, for the Permissions window to suggest.
    func readPhoneApps() {
        let read = system.phoneApps
        Task.detached { [weak self] in
            let apps = read()
            await self?.show(apps)
        }
    }

    private func show(_ apps: [PhoneApp]) { phoneApps = apps }

    /// Turn the relay on or off, off the main thread.
    func setRelay(on: Bool) {
        guard let hostname = facts.hostname else { return }
        changeAgent { [system] in try system.setRelay(on, hostname) }
    }

    /// Install the agent of this app's version over an older one, with the options it has.
    func updateAgent() {
        guard facts.hostname != nil else { return changeAgent { [system] in try system.installAgent() } }
        setRelay(on: facts.relayOn)
    }

    private func changeAgent(_ change: @escaping @Sendable () throws -> Void) {
        guard !facts.switching else { return }
        facts.failure = nil
        facts.switching = true
        refresh()
        Task.detached { [weak self] in
            let failure: String? = {
                do { try change() } catch { return error.localizedDescription }
                return nil
            }()
            await self?.finishSwitch(failure)
        }
    }

    private func finishSwitch(_ failure: String?) {
        facts.switching = false
        facts.failure = failure
        if failure == nil { startedAt = Date() }
        refresh()
    }

    /// Accept the open alarms, then bring the relay back.
    func trustAlarms() {
        guard change({ try system.trust(facts.alarms) }) else { return }
        setRelay(on: true)
    }

    /// Run `body`, show why it failed, and read the facts again.
    @discardableResult
    func change(_ body: () throws -> Void) -> Bool {
        var failure: String?
        do { try body() } catch { failure = error.localizedDescription }
        facts.failure = failure
        refresh()
        return failure == nil
    }
}
