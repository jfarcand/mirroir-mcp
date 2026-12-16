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
// ABOUTME: The lifecycle of one certificate order: begun, ordered, challenge served, validated, finalizing, issued or failed.
// ABOUTME: Accumulates where the order stands for status reports and logs one line per milestone, naming hosts and dates only.

import Foundation

/// One order at a time, from `begin` to `issued` or `failed`. Thread-safe: the issuance
/// advances it while status readers take snapshots.
final class ACMEOrderSession: @unchecked Sendable {
    // @unchecked Sendable: `state` is guarded by `lock`.

    enum Phase: String, Equatable, Sendable {
        case idle
        case ordering
        case ordered
        /// The challenge certificate is served and the authority was told to validate.
        case validating
        case validated
        case finalizing
        case issued
        case failed
    }

    struct Snapshot: Equatable, Sendable {
        var phase: Phase = .idle
        var hostname: String?
        var startedAt: Date?
        /// The error the order ended with, when it failed.
        var failure: String?
        /// Whether an authorization was found already valid, so no challenge was needed.
        var reusedAuthorization = false
    }

    private let lock = NSLock()
    private var state = Snapshot()
    private let log: @Sendable (String) -> Void

    init(log: @escaping @Sendable (String) -> Void) {
        self.log = log
    }

    var snapshot: Snapshot { lock.withLock { state } }

    func begin(hostname: String, at date: Date) {
        lock.withLock { state = Snapshot(phase: .ordering, hostname: hostname, startedAt: date) }
    }

    func ordered() {
        let host = advance(to: .ordered)
        log("ordered a certificate for \(host)")
    }

    func authorizationAlreadyValid() {
        lock.withLock { state.reusedAuthorization = true }
    }

    func validating() {
        let host = advance(to: .validating)
        log("serving the tls-alpn-01 challenge for \(host); the authority validates through the relay")
    }

    func validated() {
        let host = advance(to: .validated)
        log("validated \(host)")
    }

    func finalizing() {
        advance(to: .finalizing)
    }

    func issued(notAfter: Date) {
        let host = advance(to: .issued)
        log("issued a certificate for \(host), valid until \(notAfter)")
    }

    func failed(_ error: Error) {
        let summary = error.localizedDescription
        let host = lock.withLock { () -> String in
            state.phase = .failed
            state.failure = summary
            return state.hostname ?? "?"
        }
        log("the order for \(host) failed: \(summary)")
    }

    /// Move to `phase`; the hostname, for the log line.
    @discardableResult
    private func advance(to phase: Phase) -> String {
        lock.withLock {
            state.phase = phase
            return state.hostname ?? "?"
        }
    }
}
