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
// ABOUTME: The certificate watch of `serve --relay`: about once an hour it reads the public logs for the relay hostname and
// ABOUTME: raises an alarm for a certificate this Mac did not order. A failed check is recorded and never stops serving.

import Foundation
import HelperLib

/// Reads Certificate Transparency for the relay hostname, from the cursor it saved, and records what it found.
final class CertificateWatcher: @unchecked Sendable {
    // @unchecked Sendable: `timer` and `stopped` are guarded by `lock`; checks run one at a time under `checkLock`.

    /// Where the watch reads and writes.
    struct Paths: Sendable {
        /// `~/.mirroir-mcp/relay`: the watch's own record.
        let relayDirectory: String
        /// `~/.mirroir-mcp/acme`: the record of this Mac's certificate keys and the ACME order history.
        let acmeDirectory: String
        /// The certificate the public listener serves, whose key is this Mac's.
        let certificatePath: String
    }

    /// What one check did.
    enum Outcome: Equatable, Sendable {
        /// The logs were read; `newAlarms` are the certificates found this time that this Mac did not order.
        case checked(newAlarms: [CertificateAlarm], end: CertificateWatchPolicy.CheckEnd)
        /// The check did not finish; nothing was concluded from it.
        case failed(CertificateWatchError)
    }

    let hostname: String
    private let fetcher: any CertificateLogFetching
    private let paths: Paths
    private let now: @Sendable () -> Date
    private let random: @Sendable (ClosedRange<TimeInterval>) -> TimeInterval
    private let log: @Sendable (String) -> Void
    private let onAlarm: @Sendable ([CertificateAlarm]) -> Void
    private let queue = DispatchQueue(label: "mirroir.certificate.watch")
    private let lock = NSLock()
    private let checkLock = NSLock()
    private var timer: DispatchSourceTimer?
    private var stopped = false

    /// - Parameter onAlarm: Called after a check that found certificates this Mac did not order,
    ///   once they are on disk.
    init(hostname: String, fetcher: any CertificateLogFetching, paths: Paths,
         now: @escaping @Sendable () -> Date = { Date() },
         random: @escaping @Sendable (ClosedRange<TimeInterval>) -> TimeInterval = { TimeInterval.random(in: $0) },
         log: @escaping @Sendable (String) -> Void = { DebugLog.persist("certificate-watch", $0) },
         onAlarm: @escaping @Sendable ([CertificateAlarm]) -> Void) {
        self.hostname = hostname
        self.fetcher = fetcher
        self.paths = paths
        self.now = now
        self.random = random
        self.log = log
        self.onAlarm = onAlarm
    }

    /// Check at a random minute within the next hour, then about every hour, until `stop`.
    func start() {
        schedule(after: CertificateWatchPolicy.firstCheckDelay + random(CertificateWatchPolicy.firstCheckSpread))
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
            next.setEventHandler { [weak self] in self?.checkAndReschedule() }
            timer = next
            next.resume()
        }
    }

    private func checkAndReschedule() {
        let end: CertificateWatchPolicy.CheckEnd
        switch check() {
        case .checked(_, let checkedEnd): end = checkedEnd
        case .failed(.rateLimited(let retryAfter)): end = .rateLimited(retryAfter: retryAfter)
        case .failed: end = .failed
        }
        schedule(after: CertificateWatchPolicy.delay(after: end) + random(CertificateWatchPolicy.jitter))
    }

    /// Read the logs from the saved cursor, page by page, and record the cursor, the time and any alarm.
    func check() -> Outcome {
        checkLock.withLock { checkOnce() }
    }

    private func checkOnce() -> Outcome {
        let started = now()
        var state = CertificateWatchState.load(hostname: hostname, from: paths.relayDirectory)
        do {
            // The certificate served now is this Mac's, whoever put it there.
            try CertificateKeyLedger.recordInstalled(certificatePath: paths.certificatePath, hostname: hostname,
                                                     at: started, in: paths.acmeDirectory)
        } catch {
            return finish(&state, failure: keyRecordFailure(error), newAlarms: [], at: started)
        }
        let baseline = state.firstCheckDone ? nil : firstCheckBaseline()
        let startCursor = state.cursor
        var candidates: [CertificateWatchPolicy.Issuance] = []
        var end = CertificateWatchPolicy.CheckEnd.completed
        var failure: CertificateWatchError?
        var pageRead = false
        for _ in 0..<CertificateWatchPolicy.maxPagesPerCheck {
            let page: CertificateWatchPolicy.Page
            do {
                let response = try fetcher.issuances(hostname: hostname, after: state.cursor)
                page = try CertificateWatchPolicy.page(of: response, now: now())
            } catch {
                failure = (error as? CertificateWatchError) ?? .transport(error.localizedDescription)
                break
            }
            pageRead = true
            guard let last = page.issuances.last else { break }
            candidates += CertificateWatchPolicy.foreign(page.issuances, hostname: hostname, knownKeys: [],
                                                         baseline: baseline, now: started)
            state.cursor = last.id
            if page.rateLimitReached {
                end = .rateLimited(retryAfter: nil)
                break
            }
        }
        // The keys are read after every page came back: a key is recorded before its order's request leaves
        // the Mac, so the key of any certificate in these pages that this Mac ordered is on disk by now.
        let knownKeys: Set<String>
        do {
            knownKeys = try CertificateKeyLedger.keys(for: hostname, in: paths.acmeDirectory)
                .union(state.trustedKeys)
                .union(CertificateWatchState.load(hostname: hostname, from: paths.relayDirectory).trustedKeys)
        } catch {
            // Nothing read is judged: the next check reads it again from the same place.
            state.cursor = startCursor
            return finish(&state, failure: keyRecordFailure(error), newAlarms: [], at: started)
        }
        // The first check is over once one reply was read, whether or not the history was read to its end.
        if pageRead { state.firstCheckDone = true }
        var newAlarms: [CertificateAlarm] = []
        for issuance in candidates where !knownKeys.contains(issuance.pubkeySHA256)
            && !state.alarms.contains(where: { $0.id == issuance.id }) {
            let alarm = CertificateAlarm(issuance, detectedAt: started)
            state.alarms.append(alarm)
            newAlarms.append(alarm)
        }
        if let failure { return finish(&state, failure: failure, newAlarms: newAlarms, at: started) }
        state.lastCheckedAt = started
        save(state)
        log("checked the public logs for \(hostname): " + (newAlarms.isEmpty ? "no certificate this Mac did not order"
            : "\(newAlarms.count) certificate(s) this Mac did not order"))
        raise(newAlarms)
        return .checked(newAlarms: newAlarms, end: end)
    }

    /// What the first check may excuse: the orders recorded as issued with the directory serve uses now (a test
    /// authority's certificate never excuses a public one), and the certificate installed now.
    private func firstCheckBaseline() -> CertificateWatchPolicy.Baseline {
        let acme = ACMEState.load(from: paths.acmeDirectory)
        let issuedOrders = (acme?.attempts ?? [])
            .filter { $0.outcome == .issued && $0.hostname.lowercased() == hostname.lowercased()
                && $0.directory == acme?.directory }
            .map(\.at)
        return CertificateWatchPolicy.Baseline(
            issuedOrders: issuedOrders,
            installedNotBefore: CertificateKeyLedger.installedNotBefore(certificatePath: paths.certificatePath,
                                                                        hostname: hostname))
    }

    private func keyRecordFailure(_ error: Error) -> CertificateWatchError {
        (error as? CertificateWatchError) ?? .keyRecord(error.localizedDescription)
    }

    /// Record a check that did not finish, keeping what it read before it stopped.
    private func finish(_ state: inout CertificateWatchState, failure: CertificateWatchError,
                        newAlarms: [CertificateAlarm], at date: Date) -> Outcome {
        state.lastError = failure.localizedDescription
        state.lastErrorAt = date
        save(state)
        log("could not check the public logs for \(hostname): \(failure.localizedDescription)")
        raise(newAlarms)
        return .failed(failure)
    }

    private func raise(_ alarms: [CertificateAlarm]) {
        guard !alarms.isEmpty else { return }
        for alarm in alarms { log(CertificateWatchReport.logLine(alarm, hostname: hostname)) }
        onAlarm(alarms)
    }

    private func save(_ state: CertificateWatchState) {
        do {
            try state.saveMerged(to: paths.relayDirectory)
        } catch {
            log("the certificate watch could not be recorded: \(error.localizedDescription)")
        }
    }
}
