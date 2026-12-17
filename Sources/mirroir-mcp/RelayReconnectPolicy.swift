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
// ABOUTME: What the connector does after a relay tunnel ends: reconnect at once, back off, wait out a refused certificate, or stop.
// ABOUTME: Also the order of ENROL and ATTACH attempts that makes an enrolment safe to repeat after a lost answer.

import Foundation

/// The reconnect rules of the tunnel protocol. Pure: the random source is passed in.
enum RelayReconnectPolicy {

    /// Seconds of the first backoff ceiling.
    static let baseDelay: TimeInterval = 1
    /// Seconds of the largest backoff ceiling.
    static let maxDelay: TimeInterval = 60
    /// Longest wait before reconnecting after the relay's planned shutdown.
    static let plannedShutdownMaxDelay: TimeInterval = 1
    /// Seconds in READY after which the count of failed attempts starts over.
    static let stableAfter: TimeInterval = 60
    /// Longest wait between two attempts while the relay's certificate does not validate.
    /// Every such wait is drawn from the upper half of it: no doubling, and no limit on the attempts.
    static let certificateBackOffMaxDelay: TimeInterval = 300
    /// The range every wait of the certificate back-off is drawn from.
    static let certificateBackOffDelays: ClosedRange<TimeInterval> =
        (certificateBackOffMaxDelay / 2)...certificateBackOffMaxDelay

    /// Failed attempts in a row.
    struct Backoff: Equatable, Sendable {
        var attempt = 0
    }

    /// Why the connector stops and waits for the operator.
    enum StopReason: Equatable, Sendable {
        /// The relay does not know this key, or refused its signature.
        case authFailed
        case deviceRevoked
        case enrolmentRejected
        /// Another connector attached with the same key.
        case replaced
        case unsupportedVersion
        /// The relay's certificate did not validate. It stops an enrolment, which a person
        /// watches; a running connector waits it out in the certificate back-off instead.
        case certificateInvalid(String)
        case keyFailed
        /// This side shut the tunnel down itself.
        case shutdown

        /// What to tell the operator.
        var explanation: String {
            switch self {
            case .authFailed:
                return "the relay does not know this Mac's device key, or refused its signature; "
                    + "enrol again with `mirroir-mcp relay enroll`"
            case .deviceRevoked:
                return "this device was revoked at the relay; enrol again with "
                    + "`mirroir-mcp relay enroll --new-key`"
            case .enrolmentRejected:
                return "the relay refused the enrolment; pair again, or ask its operator for a new token"
            case .replaced:
                return "another machine attached with this Mac's device key and took the tunnel; if it was "
                    + "another serve of yours, stop it, then start serve again; if not, the key may be "
                    + "stolen: revoke this Mac on the relay's Devices page and enrol again with "
                    + "`mirroir-mcp relay enroll --new-key`"
            case .unsupportedVersion:
                return "the relay speaks another version of the tunnel protocol; update mirroir-mcp"
            case .certificateInvalid(let detail):
                return "the relay's certificate did not validate (\(detail))"
            case .keyFailed:
                return "the device key could not sign; enrol again with `mirroir-mcp relay enroll`"
            case .shutdown:
                return "the tunnel was shut down"
            }
        }
    }

    enum Decision: Equatable, Sendable {
        case reconnect(after: TimeInterval)
        /// The relay's certificate did not validate, with the reason in `detail`. Nothing was
        /// sent to that relay; the next attempt starts after `after` seconds.
        case certificateBackOff(after: TimeInterval, detail: String)
        case stop(StopReason)
    }

    /// What to do after a tunnel ended with `end`.
    ///
    /// - Parameters:
    ///   - readyFor: Seconds the tunnel spent in READY; nil when it never got there.
    ///   - backoff: The count of failed attempts, updated here.
    ///   - random: A uniform draw from the range it is given.
    static func decide(after end: RelayTunnelEnd, readyFor: TimeInterval?, backoff: inout Backoff,
                       random: (ClosedRange<TimeInterval>) -> TimeInterval) -> Decision {
        if let readyFor, readyFor >= stableAfter { backoff.attempt = 0 }
        switch end {
        case .keyFailed:
            return .stop(.keyFailed)
        case .transport(.certificateInvalid(let detail)):
            // Its own class: the count of failed attempts neither grows nor shapes the wait.
            return .certificateBackOff(after: random(certificateBackOffDelays), detail: detail)
        case .transport(.httpStatus(HTTPStatus.tooManyRequests)):
            return backOff(&backoff, fromLongest: true, random: random)
        case .transport:
            return backOff(&backoff, fromLongest: false, random: random)
        case .localGoaway(.noError):
            return .stop(.shutdown)
        case .relayGoaway(RelayErrorCode.noError.rawValue):
            return .reconnect(after: random(0...plannedShutdownMaxDelay))
        case .relayGoaway(let wire):
            return decide(code: RelayErrorCode(wire: wire), backoff: &backoff, random: random)
        case .localGoaway(let code):
            return decide(code: code, backoff: &backoff, random: random)
        }
    }

    private static func decide(code: RelayErrorCode, backoff: inout Backoff,
                               random: (ClosedRange<TimeInterval>) -> TimeInterval) -> Decision {
        switch code {
        case .authFailed: return .stop(.authFailed)
        case .deviceRevoked: return .stop(.deviceRevoked)
        case .enrolmentRejected: return .stop(.enrolmentRejected)
        case .replaced: return .stop(.replaced)
        case .unsupportedVersion: return .stop(.unsupportedVersion)
        case .rateLimited: return backOff(&backoff, fromLongest: true, random: random)
        case .noError, .protocolError, .frameTooLarge, .flowControlError, .handshakeTimeout, .idleTimeout,
             .connectFailed, .cancelled, .refusedStream, .internalError:
            return backOff(&backoff, fromLongest: false, random: random)
        }
    }

    /// The largest delay of failed attempt number `attempt`, counted from 0.
    static func ceiling(attempt: Int) -> TimeInterval {
        min(maxDelay, baseDelay * pow(2, TimeInterval(max(attempt, 0))))
    }

    private static func backOff(_ backoff: inout Backoff, fromLongest: Bool,
                                random: (ClosedRange<TimeInterval>) -> TimeInterval) -> Decision {
        let ceiling = fromLongest ? maxDelay : ceiling(attempt: backoff.attempt)
        backoff.attempt += 1
        return .reconnect(after: random((ceiling / 2)...ceiling))
    }

    /// The HTTP statuses the reconnect rules name.
    enum HTTPStatus {
        static let tooManyRequests = 429
    }
}

/// The attempts of one enrolment. A relay consumes the token in the same
/// step that binds the key, so an answer lost at that moment leaves a key
/// that is enrolled and a token that is spent; an ATTACH attempt tells.
enum RelayEnrolmentPlan {

    /// One tunnel attempt.
    enum Step: Equatable, Sendable {
        /// ENROL with the token.
        case enrol
        /// ATTACH after an ENROL that ended between AUTH and READY.
        case attachAfterLostReady
        /// ATTACH after the relay refused the ENROL.
        case attachAfterRejection
    }

    /// How an attempt went.
    enum Outcome: Equatable, Sendable {
        case ready(RelayTunnelFrame.Ready)
        case ended(RelayTunnelEnd, authSent: Bool)
    }

    enum Next: Equatable, Sendable {
        case enrolled(RelayTunnelFrame.Ready)
        /// Try `step` now.
        case attempt(Step)
        /// The same step again, when the reconnect rules allow it.
        case retry(Step, RelayTunnelEnd)
        /// The relay refused the token itself.
        case tokenRefused
    }

    /// What follows `step` after `outcome`.
    static func next(after step: Step, outcome: Outcome) -> Next {
        switch (step, outcome) {
        case (_, .ready(let ready)):
            return .enrolled(ready)
        case (.enrol, .ended(.relayGoaway(RelayErrorCode.enrolmentRejected.rawValue), _)):
            return .attempt(.attachAfterRejection)
        case (.enrol, .ended(.relayGoaway(let code), _)):
            return .retry(.enrol, .relayGoaway(code: code))
        case (.enrol, .ended(_, authSent: true)):
            // No answer after AUTH: the relay may have enrolled the key.
            return .attempt(.attachAfterLostReady)
        case (.attachAfterLostReady, .ended(.relayGoaway(RelayErrorCode.authFailed.rawValue), _)):
            return .attempt(.enrol)
        case (.attachAfterRejection, .ended(.relayGoaway(RelayErrorCode.authFailed.rawValue), _)):
            return .tokenRefused
        case (let step, .ended(let end, _)):
            return .retry(step, end)
        }
    }
}
