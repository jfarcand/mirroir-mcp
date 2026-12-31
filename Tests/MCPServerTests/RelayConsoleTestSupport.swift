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
// ABOUTME: What the relay terminal app's tests share: a display scripted by the screen last drawn, a scripted approval
// ABOUTME: socket, and a harness of console dependencies that records every effect. Test doubles only, documented below.

import Foundation
import XCTest
@testable import mirroir_mcp

/// A display that decodes every snapshot drawn and answers `nextAction` from a script of
/// steps: each waits until the last snapshot drawn matches, then returns its action. After the
/// last step, or past the deadline, it quits, so a failing test ends instead of hanging.
/// A double of the terminal: the real one needs a tty, which `swift test` does not have.
final class ScriptedConsoleDisplay: RelayConsoleDisplaying, @unchecked Sendable {
    // @unchecked Sendable: every property is guarded by `lock`.
    struct Step {
        let when: (RelayConsoleSnapshot) -> Bool
        let action: RelayConsoleAction
    }

    private let lock = NSLock()
    private var steps: [Step]
    private var snapshots: [RelayConsoleSnapshot] = []
    private var texts: [String] = []
    private var restores = 0
    private var expired = false
    private let deadline: Date
    var openError: RelayConsoleDisplayError?

    init(_ steps: [Step], seconds: TimeInterval = 10) {
        self.steps = steps
        deadline = Date().addingTimeInterval(seconds)
    }

    /// Every snapshot drawn, decoded, and its JSON text.
    var drawn: [RelayConsoleSnapshot] { lock.withLock { snapshots } }
    var drawnJSON: [String] { lock.withLock { texts } }
    /// Whether the script ran out of time before its last step.
    var timedOut: Bool { lock.withLock { expired } }
    var restoreCount: Int { lock.withLock { restores } }
    /// The screens drawn, each once in the order they first appeared.
    var screens: [RelayConsoleSnapshot.Screen] { Self.screens(of: drawn) }

    /// The screens `snapshots` show, each once in the order they first appeared.
    static func screens(of snapshots: [RelayConsoleSnapshot]) -> [RelayConsoleSnapshot.Screen] {
        snapshots.map(\.screen).reduce(into: []) { if $0.last != $1 { $0.append($1) } }
    }

    func open() throws {
        if let openError { throw openError }
    }

    func draw(_ stateJSON: String) throws {
        let snapshot = try JSONDecoder().decode(RelayConsoleSnapshot.self, from: Data(stateJSON.utf8))
        lock.withLock {
            snapshots.append(snapshot)
            texts.append(stateJSON)
        }
    }

    func nextAction(timeout: TimeInterval) -> RelayConsoleAction {
        let (step, last): (Step?, RelayConsoleSnapshot?) = lock.withLock {
            if Date() > deadline { expired = true }
            return (expired ? nil : steps.first, snapshots.last)
        }
        guard let step else { return .quit }
        // The predicate runs without the lock: it may call back into the display.
        if let last, step.when(last) {
            lock.withLock { _ = steps.removeFirst() }
            return step.action
        }
        Thread.sleep(forTimeInterval: timeout)
        return .none
    }

    func close() {}

    func restore() { lock.withLock { restores += 1 } }
}

/// One scripted connection of the approval socket: its replies in order, then silence until it
/// is closed. Records what the console sent. A double: serve's socket has its own tests.
final class ScriptedApprovalChannel: ApprovalChannel, @unchecked Sendable {
    // @unchecked Sendable: every property is guarded by `lock`.
    private let lock = NSLock()
    private var replies: [ApprovalReply]
    private var requests: [ApprovalRequest] = []
    private var closed = false
    private let closing = DispatchSemaphore(value: 0)
    /// Whether serve ends the connection once its replies are out, as it ends a wait.
    private let endsWhenDone: Bool

    init(_ replies: [ApprovalReply], endsWhenDone: Bool = false) {
        self.replies = replies
        self.endsWhenDone = endsWhenDone
    }

    var sent: [ApprovalRequest] { lock.withLock { requests } }

    func send(_ request: ApprovalRequest) throws {
        try lock.withLock {
            guard !closed else { throw ApprovalSocketError.system(what: "write", code: EPIPE) }
            requests.append(request)
        }
    }

    func receive() throws -> ApprovalReply? {
        if let reply: ApprovalReply = lock.withLock({ closed || replies.isEmpty ? nil : replies.removeFirst() }) {
            return reply
        }
        guard !endsWhenDone else { return nil }
        closing.wait()
        closing.signal()
        return nil
    }

    func close() {
        lock.withLock { closed = true }
        closing.signal()
    }
}

/// Connections handed out in order: nil stands for no serve. Past the script, every open finds
/// no serve. A double of serve's socket for the console's tests.
final class ScriptedApprovalOpener: ApprovalChannelOpening, @unchecked Sendable {
    // @unchecked Sendable: every property is guarded by `lock`.
    private let lock = NSLock()
    private var script: [ScriptedApprovalChannel?]
    private var made: [ScriptedApprovalChannel] = []
    private var attempts = 0

    init(_ script: [ScriptedApprovalChannel?]) { self.script = script }

    var channels: [ScriptedApprovalChannel] { lock.withLock { made } }
    var opens: Int { lock.withLock { attempts } }

    func open() throws -> any ApprovalChannel {
        let next: ScriptedApprovalChannel? = lock.withLock {
            attempts += 1
            guard !script.isEmpty, let channel = script.removeFirst() else { return nil }
            made.append(channel)
            return channel
        }
        guard let next else { throw ApprovalSocketError.noServe("approval.sock") }
        return next
    }
}

/// Every dependency of the console, with values a test sets and a record of every effect.
final class ConsoleHarness: @unchecked Sendable {
    // @unchecked Sendable: every `var` is guarded by `lock`.
    static let hostname = "4sesembvkosw6o3t.relay.mirroir.dev"
    static let relayURL = "https://relay.mirroir.dev"
    static let pairURI = "https://relay.mirroir.dev/pair"
    static let pairCode = "WDJB-MJHT"
    static let fingerprint = "SHA256:q3Vx9mT2rL8kP4wN7cJ1hF6yB0dZ5sA"
    static let termsURL = "https://letsencrypt.org/documents/LE-SA-v1.5.pdf"
    /// What a pairing's secrets would look like: never drawn.
    static let enrolmentToken = "enrol-token-never-drawn"
    static let deviceCode = "device-code-never-drawn"

    let lock = NSLock()
    let approvals: any ApprovalChannelOpening
    let clock = Date(timeIntervalSince1970: 1_797_595_200)
    var enrolment: RelayEnrolment?
    var agentInstalled = false
    var installOutcome = InstallAgentOutcome(exitCode: 0)
    var health = RelayAgentHealth.Report(
        answered: true, checks: [.init(name: "Accessibility", status: .ok, detail: "Accessibility: allowed")])
    /// What the agent says of the phone, one answer per ask; the last one stays.
    var phones = [RelayConsoleSnapshot.Row(status: .ok, detail: RelayConsoleText.phoneConnected)]
    var allowedRows: [RelayConsoleSnapshot.Allowed] = []
    var terms: String? = ConsoleHarness.termsURL
    var macFail = false
    /// Seconds between two tries of the approval wait.
    var approvalRetry: TimeInterval = 0.01
    /// Hold the pairing on its code until the Pair screen's action (open or copy) came.
    var gatePairing = false
    let pairGate = DispatchSemaphore(value: 0)
    private(set) var answers: [Bool?] = []
    /// Whether each pairing asked for a new device key.
    private(set) var newKeys: [Bool] = []
    private(set) var installs: [String] = []
    private(set) var opened: [String] = []
    private(set) var copied: [String] = []
    private(set) var revoked: [String] = []

    init(approvals: any ApprovalChannelOpening = ScriptedApprovalOpener([])) {
        self.approvals = approvals
    }

    func set(_ change: (ConsoleHarness) -> Void) { lock.withLock { change(self) } }
    func read<T>(_ value: (ConsoleHarness) -> T) -> T { lock.withLock { value(self) } }

    static func enrolled(at date: Date) -> RelayEnrolment {
        RelayEnrolment(relayURL: relayURL, deviceHostname: hostname, trustedCAFile: nil, keyThumbprint: "thumb",
                       enrolledAt: date)
    }

    func dependencies() -> RelayConsole.Dependencies {
        let now = clock
        var dependencies = RelayConsole.Dependencies(
            now: { now },
            version: "0.56.0",
            macFacts: { [self] in
                RelayConsoleState.MacFacts(
                    version: "0.56.0",
                    macOS: DoctorCheck(name: "macOS version", status: .passed, detail: "macOS 27.2.1", fixHint: nil),
                    canCreateKeys: !read(\.macFail),
                    enrolledHostname: read(\.enrolment)?.deviceHostname)
            },
            enrolment: { [self] in read(\.enrolment) },
            agentInstalled: { [self] in read(\.agentInstalled) },
            pair: { [self] newKey, progress, confirm in
                lock.withLock { newKeys.append(newKey) }
                progress(.codeShown(host: "relay.mirroir.dev", uri: Self.pairURI, code: Self.pairCode,
                                    lifetime: 600, fingerprint: Self.fingerprint))
                progress(.pollUnreachable(wait: 20))
                if read(\.gatePairing) { _ = pairGate.wait(timeout: .now() + 5) }
                let answer = confirm(RelayPairingConfirmation(account: "ada@example.com", provider: "GitHub",
                                                              host: "relay.mirroir.dev", timeout: 5))
                lock.withLock { answers.append(answer) }
                switch answer {
                case true?: set { $0.enrolment = Self.enrolled(at: now) }
                case false?: throw RelayCommand.Failure.notConfirmed
                case nil: throw RelayCommand.Failure.noAnswer(seconds: 5)
                }
            },
            fetchTerms: { [self] in read(\.terms) },
            installAgent: { [self] hostname in
                lock.withLock {
                    installs.append(hostname)
                    agentInstalled = installOutcome.exitCode == 0
                    return installOutcome
                }
            },
            agentHealth: { [self] in read(\.health) },
            agentPhone: { [self] in lock.withLock { phones.count > 1 ? phones.removeFirst() : phones[0] } },
            tunnel: {
                (RelayTunnelState(phase: .up, detail: "tunnel up", at: now, pid: getpid()), true)
            },
            certificate: { _ in
                RelayCertificateReport.Facts(certificate: .valid(notAfter: now.addingTimeInterval(86_400 * 80)),
                                             state: nil)
            },
            allowed: { [self] in read(\.allowedRows) },
            revoke: { [self] grantID in lock.withLock { revoked.append(grantID) } },
            approvals: approvals,
            openURL: { [self] url in
                lock.withLock { opened.append(url) }
                pairGate.signal()
            },
            copy: { [self] text in
                lock.withLock { copied.append(text) }
                pairGate.signal()
            })
        dependencies.tick = 0.005
        // Long enough for a step that passed to be drawn before the setup moves on.
        dependencies.stepDwell = 0.05
        dependencies.healthInterval = 0.05
        dependencies.phoneInterval = 0.05
        dependencies.healthRetry = 0.01
        dependencies.approvalRetry = read(\.approvalRetry)
        return dependencies
    }

    /// A waiting request from `name`, whose page asks for `code` (shown in groups, as `ApprovalCode.display` does).
    static func request(_ name: String, code: String, redirect: String) throws -> ApprovalSummary {
        ApprovalSummary(try ApprovalDeskHarness.request(clientID: "https://\(name).example/client.json", name: name,
                                                        redirect: redirect),
                        address: "203.0.113.7", ageSeconds: 3, code: code.replacingOccurrences(of: "-", with: ""))
    }
}

/// Snapshot predicates for the scripted display's steps.
extension ScriptedConsoleDisplay.Step {
    static func on(_ screen: RelayConsoleSnapshot.Screen, _ action: RelayConsoleAction) -> Self {
        .init(when: { $0.screen == screen }, action: action)
    }

    static func when(_ condition: @escaping (RelayConsoleSnapshot) -> Bool, _ action: RelayConsoleAction) -> Self {
        .init(when: condition, action: action)
    }
}
