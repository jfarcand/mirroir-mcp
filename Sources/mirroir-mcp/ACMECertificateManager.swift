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
// ABOUTME: Keeps serve's certificate for the relay hostname valid: issues one when there is none, renews it when due
// ABOUTME: (ARI when offered, else at 2/3 of its life), backs off after failures, and records what it did for status and doctor.

import CryptoKit
import Foundation
import HelperLib

/// Owns the certificate files of `serve --relay`. Never orders in a loop: every order goes through
/// `ACMEAttemptPolicy`, whose history is kept on disk, so a restarted serve obeys the same limits.
final class ACMECertificateManager: @unchecked Sendable {
    // @unchecked Sendable: `tunnelUp`, `timer`, `stopped` and `onServable` are guarded by `lock`; passes run on `queue`.

    /// The ACME part of a `serve --relay` command line.
    struct Options: Equatable, Sendable {
        let directoryURL: String
        let contact: String?
        /// PEM certificates trusted for the directory's own certificate, instead of the system roots.
        let caFile: String?
    }

    /// What one pass found or did.
    enum Outcome: Equatable {
        /// A servable certificate is on disk; it is renewed at `renewal`.
        case serving(renewal: Date)
        /// A certificate was issued and written; it is renewed at `renewal`.
        case issued(renewal: Date)
        /// An order is due but must wait: after a failure, at a cap, or for the tunnel.
        case waiting(until: Date, reason: String)
        /// The order failed; the next may go out at `retry`.
        case failed(String, retry: Date)
    }

    /// Seconds between two passes while the tunnel is down and an order is due.
    static let tunnelWait: TimeInterval = 30
    /// The longest between two passes, so ARI's suggested window is read again now and then.
    static let maxPassInterval: TimeInterval = 12 * 3_600

    let hostname: String
    private let options: Options
    private let certificatePath: String
    private let keyPath: String
    private let stateDirectory: String
    private let client: ACMEClient
    private let directoryURL: URL
    private let accountKeys: any ACMEAccountKeyStoring
    private let responder: any ACMEChallengeServing
    private let now: @Sendable () -> Date
    private let log: @Sendable (String) -> Void
    private let session: ACMEOrderSession
    private let queue = DispatchQueue(label: "mirroir.acme.manager")
    private let lock = NSLock()
    private var tunnelUp = false
    private var timer: DispatchSourceTimer?
    private var stopped = false
    /// Runs after each pass that leaves a servable certificate; set by `start`, which also starts the passes.
    private var onServable: (@Sendable () -> Void)?

    /// - Parameter accountKeys: Where the account key is kept: in this Mac's Secure Enclave,
    ///   with its file in `stateDirectory`, unless a test gives its own.
    /// - Throws: `ACMEError.storage` when the account key cannot be read or made, and
    ///   `SecureEnclaveKey.KeyError.unavailableForCertificates` on a Mac without a Secure Enclave.
    init(hostname: String, options: Options, certificatePath: String, keyPath: String,
         stateDirectory: String = ACMEStore.defaultDirectory, accountKeys: (any ACMEAccountKeyStoring)? = nil,
         transport: any ACMEHTTPTransporting,
         responder: any ACMEChallengeServing, now: @escaping @Sendable () -> Date = { Date() },
         log: @escaping @Sendable (String) -> Void = { DebugLog.persist("acme", $0) },
         sleep: @escaping @Sendable (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) throws {
        guard let directoryURL = URL(string: options.directoryURL), directoryURL.scheme == "https" else {
            throw ACMEError.storage("the ACME directory \(options.directoryURL) is not an https URL")
        }
        self.hostname = hostname
        self.options = options
        self.certificatePath = certificatePath
        self.keyPath = keyPath
        self.stateDirectory = stateDirectory
        self.responder = responder
        self.now = now
        self.log = log
        session = ACMEOrderSession(log: log)
        self.directoryURL = directoryURL
        let keys = accountKeys ?? ACMEAccountKeys(directory: stateDirectory)
        self.accountKeys = keys
        client = ACMEClient(directoryURL: directoryURL, accountKey: try keys.accountKey(for: directoryURL),
                            transport: transport, sleep: sleep)
    }

    /// The order in progress, for status reports.
    var order: ACMEOrderSession.Snapshot { session.snapshot }

    /// The tunnel came up for this hostname (`true`) or went down.
    func tunnelChanged(up: Bool) {
        let cameUp = lock.withLock { () -> Bool in
            defer { tunnelUp = up }
            return up && !tunnelUp && onServable != nil
        }
        // An order waiting for the tunnel goes out as soon as it is back.
        if cameUp { schedule(after: 0) }
    }

    /// Run passes on the manager's queue: now, then whenever the last one said. `onServable`
    /// runs after each pass that leaves a servable certificate on disk.
    func start(onServable: @escaping @Sendable () -> Void) {
        lock.withLock { self.onServable = onServable }
        schedule(after: 0)
    }

    func stop() {
        lock.withLock {
            stopped = true
            timer?.cancel()
            timer = nil
        }
    }

    private func schedule(after delay: TimeInterval) {
        lock.withLock {
            guard !stopped else { return }
            timer?.cancel()
            let next = DispatchSource.makeTimerSource(queue: queue)
            next.schedule(deadline: .now() + max(0, delay))
            next.setEventHandler { [weak self] in self?.passAndReschedule() }
            timer = next
            next.resume()
        }
    }

    private func passAndReschedule() {
        let outcome = pass()
        let current = now()
        let next: Date
        switch outcome {
        case .serving(let renewal), .issued(let renewal):
            lock.withLock { onServable }?()
            next = renewal
        case .waiting(let until, _), .failed(_, let until):
            next = until
        }
        schedule(after: min(next.timeIntervalSince(current), Self.maxPassInterval))
    }

    /// Look at the certificate on disk and order a new one when it is missing or due and the policy allows.
    func pass() -> Outcome {
        let current = now()
        var state = loadState()
        defer { save(state) }
        let existing = try? TLSListener.loadServable(certificatePath: certificatePath, keyPath: keyPath,
                                                     host: hostname, now: current)
        var replaces: String?
        if let existing {
            let leaf = Array(SecCertificateCopyData(existing.leaf) as Data)
            let identifier = ACMECertificateID.of(leaf)
            let renewal = renewalDate(of: existing, certificateID: identifier)
            state.nextRenewal = renewal
            guard ACMERenewalSchedule.isDue(renewal: renewal, now: current) else { return .serving(renewal: renewal) }
            log("renewal due for \(hostname) (scheduled \(renewal))")
            replaces = identifier
        }
        if let wait = ACMEAttemptPolicy.earliestAttempt(history: state.attempts, hostname: hostname,
                                                        directory: options.directoryURL, now: current) {
            state.nextAttempt = wait
            log("backing off: the next order for \(hostname) goes out at \(wait)")
            return existing != nil ? .serving(renewal: wait) : .waiting(until: wait, reason: "back-off")
        }
        guard lock.withLock({ tunnelUp }) else {
            let retry = current + Self.tunnelWait
            return existing != nil ? .serving(renewal: retry) : .waiting(until: retry, reason: "tunnel down")
        }
        return order(replacing: replaces, state: &state, at: current)
    }

    private func order(replacing replaces: String?, state: inout ACMEState, at current: Date) -> Outcome {
        let request = ACMEIssuance.Request(hostname: hostname, agreeToTerms: true, contact: options.contact,
                                           replaces: replaces)
        // On disk before anything is sent: a serve cut short mid-order still finds it and backs off.
        record(.started, in: &state, at: current)
        save(state)
        // Once the directory knows this key's account, whatever an earlier account left can go.
        defer { if client.hasAccount { accountKeys.accountWorks(for: directoryURL) } }
        do {
            let issued = try ACMEIssuance.run(request, client: client, responder: responder, session: session,
                                              now: current, recordKey: recordKey)
            try ACMEStore.installCertificate(chainPEM: issued.chainPEM, keyPEM: issued.keyPEM,
                                             certificatePath: certificatePath, keyPath: keyPath)
            record(.issued, in: &state, at: current)
            state.lastIssuedAt = current
            state.nextAttempt = nil
            let renewal = renewalDate(of: issued.identity, certificateID: ACMECertificateID.of(issued.leaf))
            state.nextRenewal = renewal
            log("installed the certificate for \(hostname) in \(certificatePath); renewal at \(renewal)")
            return .issued(renewal: renewal)
        } catch {
            let failedValidation = (error as? ACMEError)?.isFailedValidation ?? false
            record(failedValidation ? .failedValidation : .failed, in: &state, at: current)
            state.lastError = error.localizedDescription
            state.lastErrorAt = current
            let retry = ACMEAttemptPolicy.earliestAttempt(history: state.attempts, hostname: hostname,
                                                          directory: options.directoryURL, now: current)
                ?? current + ACMEAttemptPolicy.firstBackoff
            state.nextAttempt = retry
            log("backing off: the next order for \(hostname) goes out at \(retry)")
            return .failed(error.localizedDescription, retry: retry)
        }
    }

    /// Keep the SPKI digest of a certificate key about to be ordered, where the certificate watch reads it.
    private func recordKey(_ key: P256.Signing.PublicKey) throws {
        let digest = CertificateKeyLedger.spkiSHA256(of: key)
        try CertificateKeyLedger.record(digest, hostname: hostname, source: .ordered, at: now(), in: stateDirectory)
        log("recorded the key of the certificate about to be ordered for \(hostname) (SPKI SHA-256 \(digest))")
    }

    /// When to renew `identity`: in ARI's window when the directory offers ARI, else at 2/3 of its life.
    private func renewalDate(of identity: TLSIdentity, certificateID: String?) -> Date {
        let notBefore = TLSListener.notBefore(identity.leaf) ?? now()
        let notAfter = TLSListener.notAfter(identity.leaf) ?? now()
        var window: ACMEMessages.RenewalInfo.Window?
        if let certificateID {
            window = (try? client.renewalInfo(certificateID: certificateID))??.suggestedWindow
        }
        return ACMERenewalSchedule.renewalDate(notBefore: notBefore, notAfter: notAfter, window: window)
    }

    /// Add the attempt made at `date`, or settle the `started` one recorded for it.
    private func record(_ outcome: ACMEAttemptPolicy.Attempt.Outcome, in state: inout ACMEState, at date: Date) {
        let attempt = ACMEAttemptPolicy.Attempt(at: date, hostname: hostname, directory: options.directoryURL,
                                                outcome: outcome)
        if outcome != .started, let last = state.attempts.last, last.outcome == .started, last.at == date,
           last.hostname == hostname, last.directory == options.directoryURL {
            state.attempts[state.attempts.count - 1] = attempt
        } else {
            state.attempts.append(attempt)
        }
        state.attempts = ACMEAttemptPolicy.pruned(state.attempts, now: date)
    }

    private func loadState() -> ACMEState {
        var state = ACMEState.load(from: stateDirectory) ?? ACMEState(directory: options.directoryURL, hostname: hostname)
        if state.directory != options.directoryURL || state.hostname != hostname {
            // Another name or directory: its attempts still count (the policy filters them), its dates do not.
            state = ACMEState(directory: options.directoryURL, hostname: hostname, attempts: state.attempts)
        }
        return state
    }

    private func save(_ state: ACMEState) {
        do {
            try state.save(to: stateDirectory)
        } catch {
            log("the ACME state could not be recorded: \(error.localizedDescription)")
        }
    }
}
