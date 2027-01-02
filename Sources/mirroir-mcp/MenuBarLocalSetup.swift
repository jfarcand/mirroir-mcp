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
// ABOUTME: Sets mirroir up on this Mac, with no relay: the background agent, its two macOS permissions, what the apps may do, then the apps.
// ABOUTME: Drives the window that opens the first time, and again from "Connect an app on this Mac".

import Foundation

/// One run of the window that sets mirroir up on this Mac.
///
/// Lifecycle: `start()` when the window opens, `stop()` when it closes. An install that began goes on.
@MainActor
final class MenuBarLocalSetup: ObservableObject {

    enum Step: Equatable { case permissions, access, apps }

    /// One of the two macOS permissions the agent needs.
    struct Grant: Equatable, Identifiable {
        let pane: PermissionGuidance.Pane
        /// Nil until the agent has said.
        var isOn: Bool?
        var id: String { pane.title }
    }

    @Published private(set) var step: Step
    @Published private(set) var grants = [PermissionGuidance.Pane.accessibility, .screenRecording].map { Grant(pane: $0) }
    /// Why the agent could not be installed.
    @Published private(set) var failure: String?
    /// The apps of this Mac; nil until they are known.
    @Published private(set) var apps: [LocalAppStatus]?
    /// The apps being connected now, those this run connected, and why others were not.
    @Published private(set) var connecting: Set<LocalApp> = []
    @Published private(set) var connected: Set<LocalApp> = []
    @Published private(set) var problems: [LocalApp: String] = [:]
    @Published private(set) var isInstalling = false

    /// What the apps may do; the choice is not offered for rules the owner wrote.
    @Published private(set) var access: LocalAccess
    @Published private(set) var isSavingAccess = false
    /// Why the choice was not kept.
    @Published private(set) var accessProblem: String?
    /// The steps of a first run, in order; empty when this run only connects one more app.
    let firstRun: [Step]
    private let system: MenuBarSystem
    /// Told of each report of the agent, so the menu need not ask again.
    private let onReport: (RelayAgentHealth.Report) -> Void
    /// Does what restarts the agent, once nothing would be lost by it.
    private let restarting: (@escaping @MainActor () -> Void) -> Void
    private var reads: Task<Void, Never>?

    /// - Parameter step: where to begin: the apps when the agent runs with both permissions.
    init(system: MenuBarSystem, step: Step, restarting: @escaping (@escaping @MainActor () -> Void) -> Void = { $0() },
         onReport: @escaping (RelayAgentHealth.Report) -> Void) {
        self.system = system
        let access = system.localAccess()
        self.access = access
        // With the permissions on, a choice left for later is asked first.
        self.step = step == .apps && access == .undecided ? .access : step
        firstRun = step == .permissions ? [.permissions] + (access == .undecided ? [.access] : []) + [.apps] : []
        self.onReport = onReport
        self.restarting = restarting
    }

    func start() {
        readApps()
        guard step == .permissions else { return }
        failure = nil
        if system.hasAgent() { readGrants() } else { install() }
    }

    func stop() { reads?.cancel() }

    private func install() {
        guard !isInstalling else { return }
        isInstalling = true
        let install = system.installAgent
        Task.detached { [weak self] in
            var failure: String?
            do { try install() } catch { failure = error.localizedDescription }
            await self?.installed(failure)
        }
    }

    private func installed(_ failure: String?) {
        isInstalling = false
        self.failure = failure
        if failure == nil { readGrants() }
    }

    /// Ask the agent for its permissions until both are on.
    private func readGrants() {
        reads?.cancel()
        let ask = system.console.agentHealth
        let wait = system.console.healthRetry
        reads = Task.detached { [weak self] in
            while !Task.isCancelled {
                let report = ask()
                guard !Task.isCancelled, await self?.take(report) == false else { return }
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }
    }

    /// Show what `report` says. True once both permissions are on.
    private func take(_ report: RelayAgentHealth.Report) -> Bool {
        guard report.answered else { return false }
        onReport(report)
        for index in grants.indices {
            let checks = report.checks.filter { $0.name == grants[index].pane.title }
            grants[index].isOn = checks.isEmpty ? nil : checks.allSatisfy { $0.status != .fail }
        }
        guard !RelayAgentHealth.grantMissing(in: report) else { return false }
        step = access == .undecided ? .access : .apps
        return true
    }

    /// Whether quitting now would leave the agent stopped.
    var isChangingAgent: Bool { isInstalling || isSavingAccess }

    // MARK: - What the apps may do

    /// Let the apps of this Mac do what `choice` says.
    func choose(_ choice: LocalAccess) {
        guard !isSavingAccess else { return }
        accessProblem = nil
        guard choice != access else { return step = .apps }
        restarting { [weak self] in self?.save(choice) }
    }

    private func save(_ choice: LocalAccess) {
        guard !isSavingAccess else { return }
        isSavingAccess = true
        let save = system.setLocalAccess
        let read = system.localAccess
        Task.detached { [weak self] in
            var problem: String?
            do { try save(choice) } catch { problem = error.localizedDescription }
            await self?.chose(problem: problem, access: read())
        }
    }

    private func chose(problem: String?, access: LocalAccess) {
        isSavingAccess = false
        accessProblem = problem
        self.access = access
        if problem == nil { step = .apps }
    }

    /// Leave the choice for later: the apps may look only until then.
    func decideLater() {
        accessProblem = nil
        step = .apps
    }

    func changeAccess() { step = .access }

    // MARK: - The apps

    private func readApps() {
        let read = system.localApps
        Task.detached { [weak self] in
            let apps = read()
            await self?.show(apps)
        }
    }

    private func show(_ apps: [LocalAppStatus]) { self.apps = apps }

    /// Have `app` use the iPhone through mirroir.
    func connect(_ app: LocalApp) {
        guard connecting.insert(app).inserted else { return }
        problems[app] = nil
        let connect = system.connectLocalApp
        let read = system.localApps
        Task.detached { [weak self] in
            var problem: String?
            do { try connect(app) } catch { problem = error.localizedDescription }
            let apps = read()
            await self?.finished(app, problem: problem, apps: apps)
        }
    }

    private func finished(_ app: LocalApp, problem: String?, apps: [LocalAppStatus]) {
        connecting.remove(app)
        problems[app] = problem
        if problem == nil { connected.insert(app) }
        self.apps = apps
    }
}
