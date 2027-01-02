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
// ABOUTME: The relay terminal app's steps: where it starts, when a step moves on, the workers each step runs,
// ABOUTME: and the snapshot of the step on screen with the rows its actions name.

import Foundation

extension RelayConsole {

    // MARK: - Where the flow starts and moves

    /// Start where the facts say: the panel for an enrolled Mac whose agent runs the relay,
    /// This Mac's checks otherwise. Called with `lock` held.
    func begin() {
        refreshEnrolment()
        if hostname != nil, !pairsAgain, dependencies.agentInstalled() {
            enterPanel()
        } else {
            enterChecks()
        }
    }

    /// Move on when a step's conditions hold. Called with `lock` held, once per tick.
    func advance() {
        let now = RelayConsole.uptime()
        if message?.kind == .info, now - messageAt >= dependencies.infoLifetime { message = nil }
        switch phase {
        case .checks:
            guard autoAdvance, !macChecks.contains(where: { $0.status == .fail }),
                  now - checksShownAt >= dependencies.stepDwell else { return }
            autoAdvance = false
            if hostname == nil || pairsAgain { startPairing() } else { startTerms() }
        case .start:
            // The agent's grants hold the step too: a missing one is fixed here, with o and r.
            let rows = statusRows()
            guard install == .done, let health, health.answered, !RelayAgentHealth.grantMissing(in: health),
                  rows.tunnel.status == .ok, rows.certificate.status == .ok else {
                startReadyAt = nil
                return
            }
            // Every row green is drawn before the step moves on.
            guard let ready = startReadyAt else {
                startReadyAt = now
                return
            }
            guard now - ready >= dependencies.stepDwell else { return }
            // A client already allowed has no reason to ask again, so Connect would wait for nothing.
            if dependencies.allowed().isEmpty { enterConnect() } else { enterPanel() }
        case .connect:
            if !listener.current.pending.isEmpty || !dependencies.allowed().isEmpty { enterPanel() }
        case .pairing, .terms, .panel, .guests:
            return
        }
    }

    /// `r`: check again, or try the failed step again. Called without `lock`.
    func recheck() {
        lock.withLock {
            switch phase {
            case .checks:
                message = nil
                autoAdvance = true
                begin()
                // A recheck that passes moves on at once: the person has read the screen.
                checksShownAt = 0
            case .start:
                if case .failed = install { startInstall() }
            case .pairing, .terms, .connect, .panel, .guests:
                break
            }
        }
        healthWake.signal()
    }

    /// `a` on Terms: the person agreed, so the agent is installed with ACME on.
    func acceptTerms() {
        lock.withLock {
            guard phase == .terms, termsURL != nil else { return }
            startInstall()
        }
    }

    func refreshEnrolment() {
        let enrolment = dependencies.enrolment()
        hostname = enrolment?.deviceHostname
        relayHost = enrolment.flatMap { URL(string: $0.relayURL)?.host } ?? ""
    }

    func enterChecks() {
        phase = .checks
        macChecks = RelayConsoleState.macChecks(dependencies.macFacts())
        checksShownAt = RelayConsole.uptime()
    }

    func enterConnect() {
        phase = .connect
        listener.start()
    }

    func enterPanel() {
        phase = .panel
        listener.start()
        // A thread already waiting between two health asks turns to the phone at once.
        if healthStarted { healthWake.signal() } else { startHealth() }
    }

    /// A step failed: back to This Mac's checks with why, where `r` starts again.
    func fail(_ error: Error) {
        enterChecks()
        autoAdvance = false
        say(.error, error.localizedDescription + " " + RelayConsoleText.recheckToRetry)
    }

    // MARK: - Workers

    /// Pair on a thread of its own; the progress and the question come back as state.
    func startPairing() {
        phase = .pairing
        pair = nil
        message = nil
        let newKey = pairsAgain
        background("pairing") { [self] in
            do {
                try dependencies.pair(newKey, { [self] event in lock.withLock { show(event) } },
                                      { [self] question in confirm(question) })
                lock.withLock {
                    guard !stopped else { return }
                    pairsAgain = false
                    refreshEnrolment()
                    startTerms()
                }
            } catch {
                lock.withLock { if !stopped { fail(error) } }
            }
        }
    }

    /// One pairing event, as the Pair screen shows it. Called with `lock` held.
    func show(_ event: RelayPairingProgress) {
        if case .codeShown(_, let uri, let code, let lifetime, let fingerprint) = event {
            pair = .init(uri: uri, code: code,
                         expiresAt: RelayConsoleSnapshot.epochSeconds(
                             dependencies.now().addingTimeInterval(TimeInterval(lifetime))),
                         fingerprint: fingerprint)
            message = nil
        } else if pair != nil {
            pair?.notice = event.cliText
        } else {
            say(.info, event.cliText)
        }
    }

    /// Ask the pairing's question on the Confirm screen and wait for y or n, at most its timeout.
    /// Called on the pairing's thread.
    func confirm(_ confirmation: RelayPairingConfirmation) -> Bool? {
        let answered = DispatchSemaphore(value: 0)
        let asked: Bool = lock.withLock {
            guard !stopped else { return false }
            question = Question(confirmation: confirmation,
                                expiresAt: dependencies.now().addingTimeInterval(confirmation.timeout),
                                answered: answered)
            return true
        }
        guard asked else { return nil }
        let replied = answered.wait(timeout: .now() + confirmation.timeout) == .success
        return lock.withLock {
            let answer = question?.answer
            question = nil
            // The enrolment follows a yes: the Pair screen stops asking for the code.
            if replied, answer == true { pair?.approvedBy = confirmation.account }
            return replied ? answer : nil
        }
    }

    /// Read the authority's terms on a thread of its own. Called with `lock` held.
    func startTerms() {
        phase = .terms
        termsURL = nil
        background("terms") { [self] in
            do {
                let url = try dependencies.fetchTerms()
                lock.withLock {
                    guard !stopped else { return }
                    // An authority that names no terms asks for no agreement.
                    if let url { termsURL = url } else { startInstall() }
                }
            } catch {
                lock.withLock { if !stopped { fail(error) } }
            }
        }
    }

    /// Install and start the agent on a thread of its own. Called with `lock` held.
    func startInstall() {
        phase = .start
        install = .running
        message = nil
        guard let hostname else { return }
        background("install") { [self] in
            let outcome = dependencies.installAgent(hostname)
            lock.withLock {
                if outcome.exitCode == 0 {
                    install = .done
                    startHealth()
                } else {
                    install = .failed(outcome.standardError)
                    say(.error, outcome.standardError + " " + RelayConsoleText.recheckToRetry)
                }
            }
            healthWake.signal()
        }
    }

    /// Ask the agent for its health until the console stops: often until it answers, then
    /// every `healthInterval`, and at once on `r`. On the panel it asks only for the phone,
    /// every `phoneInterval`. Called with `lock` held.
    func startHealth() {
        guard !healthStarted else { return }
        healthStarted = true
        background("health") { [self] in
            while !lock.withLock({ stopped }) {
                if lock.withLock({ phase == .panel || phase == .guests }) {
                    let row = dependencies.agentPhone()
                    lock.withLock { phone = row }
                    _ = healthWake.wait(timeout: .now() + dependencies.phoneInterval)
                    continue
                }
                let report = dependencies.agentHealth()
                lock.withLock { health = report }
                let wait = report.answered ? dependencies.healthInterval : dependencies.healthRetry
                _ = healthWake.wait(timeout: .now() + wait)
            }
        }
    }

    private func background(_ name: String, _ work: @escaping @Sendable () -> Void) {
        let thread = Thread(block: work)
        thread.name = "mirroir.relay.console." + name
        thread.start()
    }

    // MARK: - The snapshot

    /// The tunnel and certificate rows. Called with `lock` held.
    func statusRows() -> (tunnel: RelayConsoleSnapshot.Row, certificate: RelayConsoleSnapshot.Row) {
        guard let hostname else {
            return (.init(status: .wait, detail: RelayConsoleText.tunnelNoReport),
                    .init(status: .wait, detail: RelayConsoleText.certificateObtaining))
        }
        let tunnel = dependencies.tunnel()
        return (RelayConsoleState.tunnelRow(tunnel.state, relayHost: relayHost, writerIsAlive: tunnel.writerIsAlive),
                RelayConsoleState.certificateRow(dependencies.certificate(hostname), now: dependencies.now()))
    }

    /// The Start step's agent row. Called with `lock` held.
    func agentRow() -> RelayConsoleSnapshot.Row {
        switch install {
        case .notStarted, .running: return .init(status: .wait, detail: RelayConsoleText.agentInstalling)
        case .failed(let why): return .init(status: .fail, detail: why)
        case .done:
            return health?.answered == true
                ? .init(status: .ok, detail: RelayConsoleText.agentRunning)
                : .init(status: .wait, detail: RelayConsoleText.agentStarting)
        }
    }

    /// The snapshot of the step on screen, and the rows its actions name. Called with `lock` held.
    func snapshotAndFrame() -> (RelayConsoleSnapshot, Frame) {
        var snapshot = RelayConsoleSnapshot(screen: .checks, version: dependencies.version)
        var allowedRows: [RelayConsoleSnapshot.Allowed] = []
        let mcpURL = hostname.map { RelayConsoleText.mcpURL(hostname: $0) }
        switch phase {
        case .checks:
            snapshot.checks = macChecks
        case .pairing:
            if let question {
                snapshot.screen = .confirm
                let asked = question.confirmation
                snapshot.confirm = .init(account: asked.account, provider: asked.provider, host: asked.host,
                                         expiresAt: RelayConsoleSnapshot.epochSeconds(question.expiresAt))
            } else {
                snapshot.screen = .pair
                snapshot.pair = pair
            }
        case .terms:
            snapshot.screen = .terms
            snapshot.terms = termsURL.map { .init(hostname: hostname ?? "", termsURL: $0) }
        case .start:
            snapshot.screen = .start
            let rows = statusRows()
            snapshot.start = .init(agent: agentRow(), tunnel: rows.tunnel, certificate: rows.certificate)
            snapshot.checks = health?.checks ?? []
        case .connect:
            snapshot.screen = .connect
            snapshot.mcpURL = mcpURL
        case .panel:
            snapshot.screen = .panel
            snapshot.mcpURL = mcpURL
            let rows = statusRows()
            let wait = listener.current
            snapshot.panel = .init(phone: phone ?? .init(status: .wait, detail: RelayConsoleText.phoneUnknown),
                                   relay: rows.tunnel, certificate: rows.certificate, listening: wait.listening,
                                   guests: guests.panelRow())
            snapshot.pending = RelayConsoleState.pending(wait.pending)
            allowedRows = dependencies.allowed()
            snapshot.allowed = allowedRows
        case .guests:
            snapshot.screen = .guests
            snapshot.mcpURL = mcpURL
            snapshot.guests = guests.snapshot()
        }
        snapshot.rail = RelayConsoleState.rail(current: snapshot.screen)
        snapshot.message = message
        // A used code has nothing left to open or copy.
        let wanted = snapshot.pair?.approvedBy == nil ? snapshot.pair : nil
        let frame = Frame(checks: snapshot.checks, pending: snapshot.pending, allowed: allowedRows,
                          pairCode: wanted?.code, pairURI: wanted?.uri,
                          termsURL: snapshot.terms?.termsURL, mcpURL: snapshot.mcpURL,
                          guestLink: snapshot.guests?.link)
        return (snapshot, frame)
    }
}
