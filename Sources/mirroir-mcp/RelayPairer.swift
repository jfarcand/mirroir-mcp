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
// ABOUTME: Pairs this Mac's device key with an account on a relay: the request that starts a pairing, then polls until it ends.
// ABOUTME: Blocking, like an enrolment. It shows the code and the waits, logs statuses and closed codes, and returns the approval or throws why not.

import Foundation

/// The device authorization grant of RFC 8628, run from the Mac. What it delivers is a
/// one-time enrolment token for this Mac's key, not an access token.
enum RelayPairer {

    /// What a pairing needs from the system; tests pass their own.
    struct Dependencies {
        let exchange: any RelayPairingExchanging
        let scheduler: any RelayScheduling
        /// The wall clock, for the time stored across runs and shown to the person.
        let now: () -> Date
        /// Where the "not before" of a refused start is kept.
        let directory: String
        /// What the person is told: the code, and each wait the relay asks for.
        let progress: (RelayPairingProgress) -> Void
        /// The log file, never the terminal. `verbose` is true for a line written only when verbose logging is on.
        let log: (_ line: String, _ verbose: Bool) -> Void
    }

    /// Why no approval came back.
    enum Failure: LocalizedError, Equatable {
        /// The relay answered 404: it has no accounts to pair with.
        case relayHasNoAccounts
        case startStopped(status: Int, code: RelayPairingErrorCode)
        case startUnreadable
        case verificationURIRefused(host: String)
        /// The relay asks for a wait that ends after a pairing could: nothing is waited for.
        case startOutlasted(status: Int, notBefore: Date)
        case certificateInvalid(String)
        case unreachable(String)
        /// The pairing started and ended without an approval, at the relay named `host`.
        case ended(RelayPairingSession.Outcome, host: String)

        var errorDescription: String? { RelayPairingText.describe(self) }
    }

    /// Pair `key` with the account of whoever types the code at `endpoint`. Blocks until
    /// the pairing is approved or over; every connection is closed before it returns.
    ///
    /// - Throws: `Failure`.
    static func pair(endpoint: RelayEndpoint, key: any RelayDeviceKey, deviceName: String,
                     dependencies: Dependencies) throws -> RelayPairingApproval {
        defer { dependencies.exchange.close() }
        let grant = try start(endpoint: endpoint, key: key, deviceName: deviceName, dependencies: dependencies)
        let session = RelayPairingSession(grant: grant, dialledHost: endpoint.host,
                                          startedAt: dependencies.scheduler.now())
        defer { session.close() }
        dependencies.progress(.codeShown(
            host: endpoint.host, uri: grant.verificationURI, code: grant.userCode, lifetime: grant.lifetime,
            fingerprint: RelayTunnelSignature.fingerprint(publicKey: key.publicKey) ?? ""))
        dependencies.log(RelayPairingText.logGrant(lifetime: grant.lifetime, interval: grant.interval), false)
        return try poll(session, endpoint: endpoint, dependencies: dependencies)
    }

    // MARK: - The start request

    private static func start(endpoint: RelayEndpoint, key: any RelayDeviceKey, deviceName: String,
                              dependencies: Dependencies) throws -> RelayPairingGrant {
        let scheduler = dependencies.scheduler
        let startedAt = scheduler.now()
        let lifetime = RelayPairingWait.retryAfterCap
        waitOutStoredRefusal(of: endpoint, dependencies: dependencies)
        let form = RelayPairingRequest.deviceAuthorization(publicKey: key.publicKey, deviceName: deviceName)
        while true {
            dependencies.log(RelayPairingText.logStart(host: endpoint.host), false)
            let reply: RelayPairingReply
            switch dependencies.exchange.post(.deviceAuthorization, form: form) {
            case .certificateInvalid(let detail):
                dependencies.log(RelayPairingText.logCertificate, false)
                throw Failure.certificateInvalid(detail)
            case .failed(let detail):
                dependencies.log(RelayPairingText.logNoAnswerAtStart, false)
                throw Failure.unreachable(detail)
            case .reply(let answer):
                reply = answer
            }
            switch RelayPairingResponse.kind(status: reply.status) {
            case .success:
                RelayPairingWaitStore.clear(in: dependencies.directory)
                return try grant(from: reply, host: endpoint.host, dependencies: dependencies)
            case .stopped:
                let code = RelayPairingResponse.errorCode(body: reply.body)
                dependencies.log(RelayPairingText.logStartStopped(status: reply.status, code: code), false)
                guard reply.status != RelayPairingResponse.notFound else { throw Failure.relayHasNoAccounts }
                throw Failure.startStopped(status: reply.status, code: code)
            case .refused:
                // No pairing exists before the first answer, so the interval is the one a pairing starts with.
                let reading = RelayPairingWait.read(reply.retryAfter)
                let wait = RelayPairingWait.afterRefusal(reading, interval: RelayPairingWait.firstInterval)
                dependencies.log(RelayPairingText.logStartRefused(
                    status: reply.status, retryAfter: reading,
                    code: RelayPairingResponse.errorCode(body: reply.body), wait: wait), false)
                let notBefore = dependencies.now().addingTimeInterval(TimeInterval(wait))
                store(notBefore, for: endpoint, dependencies: dependencies)
                guard scheduler.now() - startedAt + TimeInterval(wait) < TimeInterval(lifetime) else {
                    throw Failure.startOutlasted(status: reply.status, notBefore: notBefore)
                }
                dependencies.progress(.startRefused(status: reply.status, wait: wait))
                scheduler.wait(TimeInterval(wait))
            }
        }
    }

    /// A run inside the wait an earlier run was given sends nothing before that wait is over.
    private static func waitOutStoredRefusal(of endpoint: RelayEndpoint, dependencies: Dependencies) {
        guard let notBefore = RelayPairingWaitStore.notBefore(for: endpoint.url, in: dependencies.directory) else {
            return
        }
        let ahead = notBefore.timeIntervalSince(dependencies.now())
        guard ahead > 0 else { return }
        // A stored time further ahead than any wait a relay can ask for is a clock that moved.
        let wait = Int(min(ahead, TimeInterval(RelayPairingWait.retryAfterCap)).rounded(.up))
        dependencies.progress(.storedWait(wait: wait))
        dependencies.log(RelayPairingText.logStoredWait(wait), false)
        dependencies.scheduler.wait(TimeInterval(wait))
    }

    private static func store(_ notBefore: Date, for endpoint: RelayEndpoint, dependencies: Dependencies) {
        do {
            try RelayPairingWaitStore.save(notBefore: notBefore, for: endpoint.url, in: dependencies.directory)
        } catch {
            dependencies.log(RelayPairingText.logWaitNotStored, false)
        }
    }

    private static func grant(from reply: RelayPairingReply, host: String,
                              dependencies: Dependencies) throws -> RelayPairingGrant {
        switch RelayPairingResponse.grant(body: reply.body, dialledHost: host) {
        case .success(let grant):
            return grant
        case .failure(.malformed):
            dependencies.log(RelayPairingText.logStartUnreadable, false)
            throw Failure.startUnreadable
        case .failure(.verificationURIRefused):
            // Neither the code nor the address is shown: a person must not be sent anywhere by them.
            dependencies.log(RelayPairingText.logVerificationURIRefused, false)
            throw Failure.verificationURIRefused(host: host)
        }
    }

    // MARK: - The polls

    private static func poll(_ session: RelayPairingSession, endpoint: RelayEndpoint,
                             dependencies: Dependencies) throws -> RelayPairingApproval {
        var step = session.begin()
        while true {
            switch step {
            case .finished(.approved(let approval)):
                return approval
            case .finished(let outcome):
                throw Failure.ended(outcome, host: endpoint.host)
            case .expire(let after):
                dependencies.scheduler.wait(after)
                throw Failure.ended(.expired, host: endpoint.host)
            case .poll(let after):
                dependencies.scheduler.wait(after)
                guard let form = session.tokenRequest() else { throw Failure.ended(.expired, host: endpoint.host) }
                let answered = session.record(dependencies.exchange.post(.token, form: form),
                                              now: dependencies.scheduler.now())
                report(answered.event, next: answered.step, endpoint: endpoint, dependencies: dependencies)
                step = answered.step
            }
        }
    }

    /// Log one answer, and tell the person what only they can act on.
    private static func report(_ event: RelayPairingSession.Event, next: RelayPairingSession.Step,
                               endpoint: RelayEndpoint, dependencies: Dependencies) {
        let entry = RelayPairingText.log(event)
        dependencies.log(entry.line, entry.verbose)
        switch event {
        case .pending, .slowDown, .ended:
            break
        case .unreachable(let wait, let codeStillGood):
            if codeStillGood {
                dependencies.progress(.pollUnreachable(wait: wait))
            } else {
                dependencies.log(RelayPairingText.logWaitPastLifetime(wait), false)
            }
        case .refused(let status, _, _, let wait, let codeStillGood):
            guard !codeStillGood else {
                return dependencies.progress(.pollRefused(status: status, wait: wait))
            }
            // No poll can follow: the person is told now, not when the code's time is over.
            dependencies.log(RelayPairingText.logWaitPastLifetime(wait), false)
            let notBefore = dependencies.now().addingTimeInterval(TimeInterval(wait))
            store(notBefore, for: endpoint, dependencies: dependencies)
            var endsIn = 0
            if case .expire(let after) = next { endsIn = Int(after.rounded(.up)) }
            dependencies.progress(.pollOutlasted(
                status: status, wait: wait, endsIn: endsIn, after: RelayPairingText.clock(notBefore)))
        }
    }
}
