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
// ABOUTME: One pairing from the relay's grant to its end: when the next poll goes out, and what each answer means.
// ABOUTME: A session accumulator: it never reads a clock, never sends, and none of its steps or events holds wire text.

import Foundation

/// The state of one pairing (RFC 8628 sections 3.4 and 3.5). The caller sends the
/// requests and waits; the session says what to do after each answer.
final class RelayPairingSession: @unchecked Sendable {
    // @unchecked Sendable: every mutable property is guarded by `lock`.

    /// How a pairing ended.
    enum Outcome: Equatable, Sendable {
        case approved(RelayPairingApproval)
        case denied
        case expired
        /// The relay no longer knows the device code.
        case unknownPairing
        /// An answer that ends a pairing: its status, and the code read from it.
        case stopped(status: Int, code: RelayPairingErrorCode)
        case unreadableApproval
        case relayNamedAnotherHost
        case certificateInvalid(String)
    }

    /// What the caller does next.
    enum Step: Equatable, Sendable {
        /// Wait that long, then send the token request.
        case poll(after: TimeInterval)
        /// No request fits before the lifetime ends: wait for it, then end as expired.
        case expire(after: TimeInterval)
        case finished(Outcome)
    }

    /// What an answer was, for the log and the person. No member holds text of the answer.
    enum Event: Equatable, Sendable {
        case pending(reusedConnection: Bool)
        case slowDown(interval: Int)
        /// A 429 or a 503. `codeStillGood` is false when the wait passes the code's lifetime.
        case refused(status: Int, retryAfter: RetryAfterReading, code: RelayPairingErrorCode, wait: Int,
                     codeStillGood: Bool)
        /// No answer. `codeStillGood` is false when the wait passes the code's lifetime.
        case unreachable(wait: Int, codeStillGood: Bool)
        case ended(Outcome)
    }

    private let lock = NSLock()
    private let dialledHost: String
    private let deadline: TimeInterval
    private let startedAt: TimeInterval
    private var deviceCode: RelaySecret?
    private var currentInterval: Int
    private var over = false

    /// - Parameter startedAt: The clock's reading when the grant arrived; the lifetime runs from it.
    init(grant: RelayPairingGrant, dialledHost: String, startedAt: TimeInterval) {
        self.dialledHost = dialledHost
        self.startedAt = startedAt
        deadline = startedAt + TimeInterval(grant.lifetime)
        deviceCode = grant.deviceCode
        currentInterval = grant.interval
    }

    /// The seconds between two polls now.
    var interval: Int { lock.withLock { currentInterval } }

    /// The first step: one interval after the grant.
    func begin() -> Step {
        lock.withLock { wait(currentInterval, from: startedAt) }
    }

    /// The body of the next poll, or nil once the pairing is over or closed.
    func tokenRequest() -> Data? {
        lock.withLock { over ? nil : deviceCode }.map { RelayPairingRequest.token(deviceCode: $0) }
    }

    /// Let go of the device code. Nothing can be polled afterwards.
    func close() {
        lock.withLock {
            over = true
            deviceCode = nil
        }
    }

    /// Take the answer to a poll, received at `now`. The status decides first; a body is
    /// read only where the status leaves a question.
    func record(_ result: RelayPairingExchangeResult, now: TimeInterval) -> (step: Step, event: Event) {
        lock.withLock {
            switch result {
            case .certificateInvalid(let detail):
                return finish(.certificateInvalid(detail))
            case .failed:
                let seconds = RelayPairingWait.afterNoAnswer(interval: currentInterval)
                let step = wait(seconds, from: now)
                return (step, .unreachable(wait: seconds, codeStillGood: step.sendsAgain))
            case .reply(let reply):
                return record(reply, now: now)
            }
        }
    }

    private func record(_ reply: RelayPairingReply, now: TimeInterval) -> (step: Step, event: Event) {
        switch RelayPairingResponse.kind(status: reply.status) {
        case .refused:
            let reading = RelayPairingWait.read(reply.retryAfter)
            let seconds = RelayPairingWait.afterRefusal(reading, interval: currentInterval)
            let step = wait(seconds, from: now)
            // The wait is decided. The code is read for the log alone.
            let code = RelayPairingResponse.errorCode(body: reply.body)
            return (step, .refused(status: reply.status, retryAfter: reading, code: code, wait: seconds,
                                   codeStillGood: step.sendsAgain))
        case .success:
            switch RelayPairingResponse.approval(body: reply.body, dialledHost: dialledHost) {
            case .success(let approval): return finish(.approved(approval))
            case .failure(.malformed): return finish(.unreadableApproval)
            case .failure(.anotherHost): return finish(.relayNamedAnotherHost)
            }
        case .stopped:
            let code = RelayPairingResponse.errorCode(body: reply.body)
            guard reply.status == RelayPairingResponse.badRequest else {
                return finish(.stopped(status: reply.status, code: code))
            }
            return recordBadRequest(code, reusedConnection: reply.reusedConnection, now: now)
        }
    }

    private func recordBadRequest(_ code: RelayPairingErrorCode, reusedConnection: Bool,
                                  now: TimeInterval) -> (step: Step, event: Event) {
        switch code {
        case .authorizationPending:
            return (wait(currentInterval, from: now), .pending(reusedConnection: reusedConnection))
        case .slowDown:
            currentInterval = min(currentInterval + RelayPairingWait.slowDownStep, RelayPairingWait.maxInterval)
            return (wait(currentInterval, from: now), .slowDown(interval: currentInterval))
        case .accessDenied:
            return finish(.denied)
        case .expiredToken:
            return finish(.expired)
        case .invalidGrant:
            return finish(.unknownPairing)
        default:
            return finish(.stopped(status: RelayPairingResponse.badRequest, code: code))
        }
    }

    /// A poll after `seconds` when it comes before the lifetime ends; otherwise the wait for that end.
    private func wait(_ seconds: Int, from now: TimeInterval) -> Step {
        let next = now + TimeInterval(seconds)
        return next < deadline ? .poll(after: TimeInterval(seconds)) : .expire(after: max(0, deadline - now))
    }

    private func finish(_ outcome: Outcome) -> (step: Step, event: Event) {
        over = true
        deviceCode = nil
        return (.finished(outcome), .ended(outcome))
    }
}

extension RelayPairingSession.Step {
    /// Whether a request follows this step.
    var sendsAgain: Bool {
        if case .poll = self { return true }
        return false
    }
}
