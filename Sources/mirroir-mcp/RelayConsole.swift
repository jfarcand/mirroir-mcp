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
// ABOUTME: The relay terminal app's session: This Mac, Pair, Certificate, Start, Connect, then the live panel.
// ABOUTME: One thread draws and reads keys; pairing, terms, install, health and approvals run beside it and only write state.

import Foundation
import HelperLib

/// The flow of `mirroir-mcp relay`, against a `RelayConsoleDisplaying`. Every operation is
/// Swift's: the display draws the snapshot it is given and says what a key meant.
///
/// Lifecycle: `run(on:)` draws, waits for an action, carries it out, and loops until quit.
/// The steps that block (the pairing, the terms, the install, the agent's health) run on their
/// own threads and change the state under `lock`; the next tick draws it.
final class RelayConsole: @unchecked Sendable {
    // @unchecked Sendable: every `var` below `lock` is read and written with `lock` held.

    /// What the console needs from the system; tests pass their own.
    struct Dependencies: Sendable {
        var now: @Sendable () -> Date = { Date() }
        var version: String = MirroirVersion.current
        /// The facts This Mac's step checks.
        var macFacts: @Sendable () -> RelayConsoleState.MacFacts
        /// The enrolment record, nil when this Mac is not enrolled.
        var enrolment: @Sendable () -> RelayEnrolment?
        /// Whether the agent is installed with the relay tunnel on.
        var agentInstalled: @Sendable () -> Bool
        /// Pair and enrol with the relay, with a new device key when `newKey` is true, telling
        /// `progress` what to show and asking `confirm`.
        var pair: @Sendable (_ newKey: Bool, _ progress: @escaping @Sendable (RelayPairingProgress) -> Void,
                             _ confirm: @escaping @Sendable (RelayPairingConfirmation) -> Bool?) throws -> Void
        /// The ACME authority's terms URL; nil when it asks for no agreement.
        var fetchTerms: @Sendable () throws -> String?
        /// Install the agent for the relay hostname, agreeing to the authority's terms, and start it.
        var installAgent: @Sendable (_ hostname: String) -> InstallAgentOutcome
        var agentHealth: @Sendable () -> RelayAgentHealth.Report
        /// The phone as the agent sees it now: a light question, asked all the time the panel is open.
        var agentPhone: @Sendable () -> RelayConsoleSnapshot.Row
        /// The tunnel's last report, and whether the agent that wrote it still runs.
        var tunnel: @Sendable () -> (state: RelayTunnelState?, writerIsAlive: Bool)
        var certificate: @Sendable (_ hostname: String) -> RelayCertificateReport.Facts
        /// The allowed clients, one row per grant.
        var allowed: @Sendable () -> [RelayConsoleSnapshot.Allowed]
        /// Withdraw one grant, as `auth revoke <grant-id>` does.
        var revoke: @Sendable (_ grantID: String) throws -> Void
        var approvals: any ApprovalChannelOpening
        /// Where serve's sharing socket and files are.
        var sharing = SharingStateFile.defaultDirectory
        /// Whether the panel follows who it is shared with. mirroir.app follows that itself.
        var followsGuests = true
        var openURL: @Sendable (String) -> Void
        var copy: @Sendable (String) -> Void
        /// Seconds the display waits for a key before the next draw.
        var tick: TimeInterval = 1
        /// Seconds a step that passed stays on screen before the next: This Mac's checks, Start's rows.
        var stepDwell: TimeInterval = 2
        var healthInterval: TimeInterval = 30
        /// Seconds between two asks for the panel's phone row.
        var phoneInterval: TimeInterval = 2
        /// Seconds between two health asks while the agent has not answered yet.
        var healthRetry: TimeInterval = 3
        /// Seconds between two tries of a busy or absent approval wait.
        var approvalRetry: TimeInterval = 5
        /// Seconds an info message stays on screen.
        var infoLifetime: TimeInterval = 5
    }

    /// Where the flow is.
    enum Phase: Equatable, Sendable {
        case checks, pairing, terms, start, connect, panel, guests
    }

    /// The rows of the frame last drawn: what an action's row number names.
    struct Frame: Equatable {
        var checks: [RelayConsoleSnapshot.Check] = []
        var pending: [RelayConsoleSnapshot.Pending] = []
        var allowed: [RelayConsoleSnapshot.Allowed] = []
        var pairCode: String?
        var pairURI: String?
        var termsURL: String?
        var mcpURL: String?
        var guestLink: String?
    }

    /// The question of a pairing, while it waits for y or n.
    struct Question {
        let confirmation: RelayPairingConfirmation
        let expiresAt: Date
        let answered: DispatchSemaphore
        var answer: Bool?
    }

    /// The agent's install, as the Start step shows it.
    enum Install: Equatable {
        case notStarted, running, done, failed(String)
    }

    let dependencies: Dependencies
    let listener: RelayConsoleListener
    let guests: RelayConsoleGuests
    let lock = NSLock()
    let healthWake = DispatchSemaphore(value: 0)

    var phase: Phase = .checks
    var macChecks: [RelayConsoleSnapshot.Check] = []
    /// When This Mac's checks were put on screen, in seconds of uptime: a screen's timing, not a date.
    var checksShownAt: TimeInterval = 0
    /// When every row of the Start step first passed, in seconds of uptime.
    var startReadyAt: TimeInterval?
    /// Whether This Mac's step moves on by itself once its checks pass: not after a failure, until `r`.
    var autoAdvance = true
    var message: RelayConsoleSnapshot.Message?
    /// When the message was put on screen, in seconds of uptime.
    var messageAt: TimeInterval = 0
    var hostname: String?
    /// The relay's host, the note of the tunnel row.
    var relayHost = ""
    var pair: RelayConsoleSnapshot.Pair?
    var question: Question?
    var termsURL: String?
    var install = Install.notStarted
    var health: RelayAgentHealth.Report?
    var phone: RelayConsoleSnapshot.Row?
    var healthStarted = false
    var frame = Frame()
    var stopped = false
    /// Whether an enrolled Mac pairs again with a new key, until that pairing is done.
    var pairsAgain: Bool

    /// - Parameter pairsAgain: pair an enrolled Mac again, for one the relay revoked or whose
    ///   address somebody else may use.
    init(dependencies: Dependencies, pairsAgain: Bool = false) {
        self.dependencies = dependencies
        self.pairsAgain = pairsAgain
        listener = RelayConsoleListener(opener: dependencies.approvals, retryDelay: dependencies.approvalRetry)
        guests = RelayConsoleGuests(directory: dependencies.sharing, retryDelay: dependencies.approvalRetry, now: dependencies.now)
    }

    // MARK: - The loop

    /// Draw, wait for an action, carry it out, until quit.
    ///
    /// - Returns: 0 after quit, 1 when the terminal failed.
    func run(on display: any RelayConsoleDisplaying) -> Int32 {
        lock.withLock { begin() }
        defer { stop() }
        while true {
            let (snapshot, drawn) = lock.withLock { () -> (RelayConsoleSnapshot, Frame) in
                advance()
                return snapshotAndFrame()
            }
            if snapshot.screen == .panel, dependencies.followsGuests { guests.start() }
            do {
                try display.draw(try snapshot.json())
                lock.withLock { frame = drawn }
            } catch let error as RelayConsoleDisplayError where error.endsDisplay {
                DebugLog.record(RelayCommand.commandName, "terminal app: \(error.localizedDescription)")
                return 1
            } catch {
                // A snapshot the display refused is a mismatch with the library: the last frame stays.
                DebugLog.record(RelayCommand.commandName, "terminal app refused a snapshot: \(error.localizedDescription)")
            }
            switch display.nextAction(timeout: dependencies.tick) {
            case .quit:
                return 0
            case .failed(let code):
                DebugLog.record(RelayCommand.commandName, "terminal app failed waiting for a key (code \(code))")
                return 1
            case let action:
                handle(action)
            }
        }
    }

    /// End every worker: the approval wait closes, and a pairing's question counts as no answer.
    func stop() {
        let waiting: Question? = lock.withLock {
            stopped = true
            return question
        }
        waiting?.answered.signal()
        listener.stop()
        guests.stop()
        healthWake.signal()
    }

    // MARK: - Actions

    /// Carry out one action of the display. Row numbers count in the frame last drawn.
    func handle(_ action: RelayConsoleAction) {
        switch action {
        case .none, .quit, .failed:
            return
        case .recheck:
            recheck()
        case .openFix(let row):
            if let url = lock.withLock({ frame.checks[safe: row]?.fixURL }) { dependencies.openURL(url) }
        case .openPairPage:
            if let uri = lock.withLock({ frame.pairURI }) { dependencies.openURL(uri) }
        case .confirmYes:
            answer(true)
        case .confirmNo:
            answer(false)
        case .acceptTerms:
            acceptTerms()
        case .openTerms:
            if let url = lock.withLock({ frame.termsURL }) { dependencies.openURL(url) }
        case .refuse(let row):
            refuse(row: row)
        case .remove(let row):
            remove(row: row)
        case .copy(let target):
            copy(target)
        case .key(let key):
            press(key)
        }
    }

    /// `g` on the panel opens the guests; there, every key is theirs until one leaves.
    private func press(_ key: RelayConsoleKey) {
        switch lock.withLock({ phase }) {
        case .panel where key == .character("g"):
            guests.open()
            lock.withLock { phase = .guests }
        case .guests:
            if !guests.press(key) { lock.withLock { enterPanel() } }
        default: break
        }
    }

    private func answer(_ yes: Bool) {
        let waiting: Question? = lock.withLock {
            guard var current = question else { return nil }
            current.answer = yes
            question = current
            return current
        }
        waiting?.answered.signal()
    }

    private func refuse(row: Int) {
        guard let request = lock.withLock({ frame.pending[safe: row] }) else { return }
        let sent = refuse(code: request.code)
        lock.withLock {
            say(sent ? .info : .error, sent ? RelayConsoleText.refused(request.client) : RelayConsoleText.refuseNotSent)
        }
    }

    /// Refuse the waiting request whose code is `code`.
    ///
    /// - Returns: false when serve could not be told.
    func refuse(code: String) -> Bool { listener.refuse(code: code) }

    /// Set what the app of the waiting request that shows `code` may do once approved.
    func choose(_ rules: CallerRules, code: String) -> Bool { listener.choose(rules, code: code) }

    /// What serve will let the app of the waiting request that shows `code` do; nil when none waits.
    func rules(ofRequest code: String) -> CallerRules? {
        listener.current.pending.first { $0.code == code }?.rules
    }

    private func remove(row: Int) {
        guard let allowed = lock.withLock({ frame.allowed[safe: row] }) else { return }
        do {
            try dependencies.revoke(allowed.id)
            lock.withLock { say(.info, RelayConsoleText.removed(allowed.client)) }
        } catch {
            lock.withLock { say(.error, error.localizedDescription) }
        }
    }

    private func copy(_ target: RelayConsoleCopyTarget) {
        let value: (text: String, what: String)? = lock.withLock {
            switch target {
            case .code: return frame.pairCode.map { ($0, RelayConsoleText.copiedCode) }
            case .mcpURL: return frame.mcpURL.map { ($0, RelayConsoleText.copiedAddress) }
            case .link: return frame.guestLink.map { ($0, RelayConsoleText.copiedLink) }
            }
        }
        guard let value else { return }
        dependencies.copy(value.text)
        lock.withLock { say(.info, RelayConsoleText.copied(value.what)) }
    }

    /// Show `text` above the keys. Called with `lock` held.
    func say(_ kind: RelayConsoleSnapshot.MessageKind, _ text: String) {
        message = RelayConsoleSnapshot.Message(kind: kind, text: text)
        messageAt = RelayConsole.uptime()
    }
}

extension RelayConsole {
    /// Seconds since boot, for how long something stayed on screen; the wall clock can jump.
    static func uptime() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
}

extension Array {
    /// The element at `index`, or nil when the index is outside the array.
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
