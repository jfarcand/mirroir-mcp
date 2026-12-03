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
// ABOUTME: The brake on wrong passwords, such as the VNC password: a failure count, a growing delay, a lockout window.
// ABOUTME: Also caps the connections that have not authenticated yet, so parallel guesses cannot outrun the delay.

import Foundation
import HelperLib

/// Slows down guessing a password, such as the eight-character VNC password.
/// Each guarded secret has its own instance, so its count is its own.
///
/// Every connection asks `begin` before the handshake starts and reports how
/// it ended with `end`. Each wrong password in a row doubles the delay before
/// its refusal is sent; at `lockoutThreshold` in a row the port refuses every
/// connection for `lockoutSeconds`, doubling with each lockout in a row. A
/// right password clears both counts. At most `maxPending` connections may be
/// between `begin` and `end` at once, so opening many sockets in parallel
/// gives no more guesses than one socket does.
///
/// Session accumulator: all state is under `lock`; the clock is injected.
final class AuthThrottle: @unchecked Sendable {

    /// Whether a new connection may try to authenticate.
    enum Admission: Equatable {
        /// It may; report the outcome with `end`.
        case admitted
        /// It may not, for `reason`, for at least `retryAfter` seconds; close
        /// it without a challenge.
        case refused(reason: String, retryAfter: TimeInterval)
    }

    /// How an admitted attempt ended.
    enum Outcome: Equatable {
        case succeeded
        case failed
        /// Closed or timed out before an answer: neither right nor wrong.
        case abandoned
    }

    private let baseDelay: TimeInterval
    private let maxDelay: TimeInterval
    private let lockoutThreshold: Int
    private let lockoutSeconds: TimeInterval
    private let maxLockoutSeconds: TimeInterval
    private let maxPending: Int
    /// What the log calls the guarded secret's door when it locks, e.g. "VNC port".
    private let subject: String
    private let now: @Sendable () -> TimeInterval

    private let lock = NSLock()
    private let releaseQueue = DispatchQueue(label: "mirroir.viewer.auth-throttle")
    private var consecutiveFailures = 0
    private var consecutiveLockouts = 0
    private var lockedUntil: TimeInterval = 0
    private var pending = 0
    /// When the last failed attempt's held slot is given back.
    private var pendingReleaseAt: TimeInterval = 0

    /// The shortest wait a refusal names, in seconds.
    static let minimumRetryAfter: TimeInterval = 1

    init(baseDelay: TimeInterval = Double(TimingConstants.viewerAuthFailureBaseDelayMs) / 1000,
         maxDelay: TimeInterval = Double(TimingConstants.viewerAuthFailureMaxDelayMs) / 1000,
         lockoutThreshold: Int = TimingConstants.viewerAuthLockoutThreshold,
         lockoutSeconds: TimeInterval = TimeInterval(TimingConstants.viewerAuthLockoutSeconds),
         maxLockoutSeconds: TimeInterval = TimeInterval(TimingConstants.viewerAuthLockoutMaxSeconds),
         maxPending: Int = TimingConstants.viewerMaxPendingHandshakes,
         subject: String = "VNC port",
         now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
        self.lockoutThreshold = lockoutThreshold
        self.lockoutSeconds = lockoutSeconds
        self.maxLockoutSeconds = maxLockoutSeconds
        self.maxPending = maxPending
        self.subject = subject
        self.now = now
    }

    /// Ask to start an authentication attempt.
    func begin() -> Admission {
        lock.withLock {
            let current = now()
            if current < lockedUntil {
                let seconds = Int((lockedUntil - current).rounded(.up))
                return .refused(reason: "too many wrong passwords; try again in \(seconds) s",
                                retryAfter: TimeInterval(seconds))
            }
            guard pending < maxPending else {
                let wait = max((pendingReleaseAt - current).rounded(.up), Self.minimumRetryAfter)
                return .refused(reason: "another connection is authenticating; try again", retryAfter: wait)
            }
            pending += 1
            return .admitted
        }
    }

    /// Report how an admitted attempt ended. Returns the delay, in seconds,
    /// to wait before sending a failure's refusal; zero otherwise. A failed
    /// attempt keeps its pending slot for that delay, so a parallel
    /// connection cannot guess while the refusal waits.
    @discardableResult
    func end(_ outcome: Outcome) -> TimeInterval {
        let delay: TimeInterval = lock.withLock {
            switch outcome {
            case .abandoned:
                pending = max(0, pending - 1)
                return 0
            case .succeeded:
                pending = max(0, pending - 1)
                consecutiveFailures = 0
                consecutiveLockouts = 0
                return 0
            case .failed:
                consecutiveFailures += 1
                let delay = min(baseDelay * pow(2, Double(consecutiveFailures - 1)), maxDelay)
                if consecutiveFailures >= lockoutThreshold {
                    let lockout = min(lockoutSeconds * pow(2, Double(consecutiveLockouts)), maxLockoutSeconds)
                    lockedUntil = now() + lockout
                    consecutiveLockouts += 1
                    // One more wrong password after the lockout locks again.
                    consecutiveFailures = lockoutThreshold - 1
                    DebugLog.persist("viewer", "\(subject) locked for \(Int(lockout)) s after repeated wrong passwords")
                }
                pendingReleaseAt = max(pendingReleaseAt, now() + delay)
                // With no refusal delay to wait out, the slot frees at once,
                // so the next attempt is judged on the failure count alone.
                if delay <= 0 { pending = max(0, pending - 1) }
                return delay
            }
        }
        if outcome == .failed, delay > 0 {
            releaseQueue.asyncAfter(deadline: .now() + delay) { [self] in
                lock.withLock { pending = max(0, pending - 1) }
            }
        }
        return delay
    }

    /// Connections between `begin` and the end of their attempt, a failed
    /// attempt's refusal delay included.
    var pendingCount: Int { lock.withLock { pending } }
}
