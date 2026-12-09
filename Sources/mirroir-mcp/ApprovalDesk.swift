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
// ABOUTME: The authorization requests waiting for the owner's code: opened only while `auth approve` waits on the Mac.
// ABOUTME: Only the local socket reads a code; a request's own browser approves it by sending that code back.

import Foundation
import HelperLib

/// Where an authorization request waits between its page and the owner's
/// terminal. A request is stored only while someone waits on the Mac, and
/// gets a code when it is stored. The terminal shows the code; the owner
/// types it on the request's page; the request is approved when the browser
/// that opened it sends that code while the wait goes on. A request belongs
/// to that browser: its page, its code's check and its answer are that
/// browser's only, and no later request takes its place. A request dropped
/// before it was approved answers its page as refused. Wrong codes are
/// counted per request and across the whole wait: too many refuse the
/// request, or end the wait.
///
/// Session accumulator: all state is under `lock`; the clock and the random
/// bytes are injected. Log lines and the change hook run after the lock is
/// released, so either may call back into the desk.
final class ApprovalDesk: @unchecked Sendable {

    /// Names one wait, so a connection that ended cannot end the next one's.
    struct WaiterID: Equatable, Sendable {
        fileprivate let value: UInt64
    }

    /// What an HTTP handler holds: it reads a request's state and sends a
    /// code its browser typed. It never reads a code.
    struct BrowserSide: Sendable {
        fileprivate let desk: ApprovalDesk

        /// Store `request`, asked from `peer` by the browser that holds the
        /// cookie value `browser`, if someone waits on the Mac.
        func open(_ request: OAuthAuthorizeEndpoint.Approved, peer: PeerAddress, browser: String) -> Opened {
            desk.open(request, peer: peer, browser: browser)
        }

        /// Where the request `handle` names stands, for the browser that
        /// holds the cookie value `browser`; `.gone` for any other. An
        /// answer is handed out once, and only to the browser that opened
        /// the request.
        func outcome(handle: String, browser: String) -> Outcome {
            desk.outcome(handle: handle, browser: browser)
        }

        /// Judge the code `typed` on the page of `handle` by the browser
        /// that holds `browser`. Another browser's code is not counted.
        func submit(handle: String, browser: String, typed: String) -> Submitted {
            desk.submit(handle: handle, browser: browser, typed: typed)
        }
    }

    /// What the local approval socket holds.
    struct OwnerSide: Sendable {
        fileprivate let desk: ApprovalDesk

        /// Begin a wait: from now on requests are stored.
        func enter() -> Entered { desk.enter() }

        /// End `waiter`'s wait and drop every waiting request.
        func leave(_ waiter: WaiterID) { desk.leave(waiter) }

        /// The waiting requests, oldest first, each with its code.
        func pending() -> [ApprovalSummary] { desk.summaries() }

        /// Refuse every waiting request. `.refused`, or `.timeLimit` when `waiter`'s wait is over.
        func refuseAll(as waiter: WaiterID) -> ApprovalReply { desk.refuseAll(as: waiter) }

        /// Run `hook` each time the waiting requests change, and when a page
        /// approves its request. One hook: a new one replaces the last.
        func onChange(_ hook: @escaping @Sendable (Change) -> Void) { desk.setHook(hook) }
    }

    private struct Waiter {
        let id: WaiterID
        let enteredAt: TimeInterval
        /// Codes every page sent in this wait that were not their request's code.
        var wrongCodes = 0
    }

    private struct Pending {
        let handle: String
        let code: String
        let request: OAuthAuthorizeEndpoint.Approved
        /// The SHA-256 of the cookie value of the browser that opened it.
        let browserHash: String
        let address: String
        let addressKey: String
        let openedAt: TimeInterval
        /// Codes its page sent that were not its code.
        var wrongCodes = 0
    }

    private struct Answered {
        let request: OAuthAuthorizeEndpoint.Approved
        let browserHash: String
        let approved: Bool
        let at: TimeInterval
    }

    /// What one call leaves to do once the lock is released.
    private struct Effects {
        var lines: [String] = []
        var changed = false
        /// How the wait ended, told instead of the list its end empties.
        var ended: Change?
    }

    private let now: @Sendable () -> TimeInterval
    private let randomBytes: @Sendable (Int) -> [UInt8]
    private let log: @Sendable (String) -> Void

    private let lock = NSLock()
    private var waiter: Waiter?
    private var waiters: UInt64 = 0
    private var pending: [Pending] = []
    private var answered: [String: Answered] = [:]
    private var hook: (@Sendable (Change) -> Void)?

    /// - Parameters:
    ///   - now: A clock that never goes back, in seconds.
    ///   - randomBytes: That many bytes no one can predict.
    ///   - log: Takes each line the desk records. No line holds a code or a handle.
    init(now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         randomBytes: @escaping @Sendable (Int) -> [UInt8] = { OAuthSecret.randomBytes($0) },
         log: @escaping @Sendable (String) -> Void = { DebugLog.persist("oauth", $0) }) {
        self.now = now
        self.randomBytes = randomBytes
        self.log = log
    }

    var browser: BrowserSide { BrowserSide(desk: self) }
    var owner: OwnerSide { OwnerSide(desk: self) }

    // MARK: - The browser side

    private func open(_ request: OAuthAuthorizeEndpoint.Approved, peer: PeerAddress, browser: String) -> Opened {
        transact { current, effects in
            guard waiter != nil else { return .nobodyWaiting }
            let key = OAuthRateLimiter.addressKey(peer.host)
            let own = pending.filter { $0.addressKey == key }.count
            // A waiting request is never replaced: whoever asks one too many
            // is refused, and the request the owner is reading stays good.
            guard own < TimingConstants.oauthApprovalMaxPendingPerAddress,
                  pending.count < TimingConstants.oauthApprovalMaxPending else {
                effects.lines.append("approval: no place left for a request from \(peer.host)")
                return .full
            }
            let handle = OAuthSecret.base64URL(randomBytes(TimingConstants.oauthApprovalHandleBytes))
            pending.append(Pending(handle: handle, code: freshCode(), request: request,
                                   browserHash: OAuthSecret.hash(browser), address: peer.host,
                                   addressKey: key, openedAt: current))
            effects.changed = true
            effects.lines.append("approval: client \(Self.printable(request.client.clientID)) asks from \(peer.host)")
            return .opened(handle: handle)
        }
    }

    private func outcome(handle: String, browser: String) -> Outcome {
        transact { _, _ in
            if let waiting = pending.first(where: { Self.same($0.handle, handle) }) {
                guard OAuthSecret.matches(presented: browser, storedHash: waiting.browserHash) else { return .gone }
                return .pending(waiting.request,
                                triesLeft: TimingConstants.oauthApprovalMaxWrongCodes - waiting.wrongCodes)
            }
            // Another browser's question leaves the answer where it is.
            guard let answer = answered[handle],
                  OAuthSecret.matches(presented: browser, storedHash: answer.browserHash) else { return .gone }
            answered[handle] = nil
            return answer.approved ? .approved(answer.request) : .refused(answer.request)
        }
    }

    private func submit(handle: String, browser: String, typed: String) -> Submitted {
        transact { current, effects in
            guard let index = pending.firstIndex(where: { Self.same($0.handle, handle) }) else {
                guard let answer = answered[handle],
                      OAuthSecret.matches(presented: browser, storedHash: answer.browserHash) else { return .gone }
                return .answered
            }
            let waiting = pending[index]
            guard OAuthSecret.matches(presented: browser, storedHash: waiting.browserHash) else { return .gone }
            let code = ApprovalCode.normalized(typed, length: TimingConstants.oauthApprovalCodeLength)
            if let code, Self.same(waiting.code, code), let owner = waiter {
                pending.remove(at: index)
                record(waiting, approved: true, at: current)
                effects.ended = .approved(owner.id, clientName: waiting.request.client.name,
                                          address: waiting.address)
                endWait(&effects, at: current, why: "client \(Self.printable(waiting.request.client.clientID)) approved "
                    + "from its page, asked from \(waiting.address)")
                return .answered
            }
            pending[index].wrongCodes += 1
            waiter?.wrongCodes += 1
            // Fresh requests from fresh addresses bring fresh tries: the wait
            // itself bounds them all.
            if let owner = waiter, owner.wrongCodes >= TimingConstants.oauthApprovalMaxWrongCodesPerWait {
                effects.ended = .tooManyWrongCodes(owner.id)
                endWait(&effects, at: current, why: "\(owner.wrongCodes) wrong codes in this wait, "
                    + "the last for the request from \(waiting.address); every waiting request refused")
                return .answered
            }
            let left = TimingConstants.oauthApprovalMaxWrongCodes - pending[index].wrongCodes
            guard left > 0 else {
                pending.remove(at: index)
                record(waiting, approved: false, at: current)
                effects.changed = true
                effects.lines.append("approval: the request from \(waiting.address) refused after "
                    + "\(TimingConstants.oauthApprovalMaxWrongCodes) wrong codes")
                return .answered
            }
            effects.lines.append("approval: a wrong code for the request from \(waiting.address) (\(left) tries left)")
            return .wrongCode(waiting.request, triesLeft: left)
        }
    }

    // MARK: - The owner side

    private func enter() -> Entered {
        transact { current, effects in
            guard waiter == nil else { return .busy }
            waiters += 1
            let entered = Waiter(id: WaiterID(value: waiters), enteredAt: current)
            waiter = entered
            effects.lines.append("approval: auth approve is waiting")
            return .waiting(entered.id)
        }
    }

    private func leave(_ id: WaiterID) {
        transact { current, effects in
            guard waiter?.id == id else { return }
            endWait(&effects, at: current, why: "auth approve left")
        }
    }

    private func summaries() -> [ApprovalSummary] {
        transact { current, _ in
            pending.map {
                ApprovalSummary($0.request, address: $0.address, ageSeconds: Int(current - $0.openedAt), code: $0.code)
            }
        }
    }

    private func refuseAll(as id: WaiterID) -> ApprovalReply {
        transact { current, effects in
            guard waiter?.id == id else { return .timeLimit }
            let count = pending.count
            endWait(&effects, at: current, why: "\(count) waiting requests refused")
            return .refused(count: count)
        }
    }

    private func setHook(_ hook: @escaping @Sendable (Change) -> Void) {
        lock.withLock { self.hook = hook }
    }

    // MARK: - State, under the lock

    /// Run `body` under the lock, after everything that ran out of time is
    /// gone; then tell the hook and record its lines, outside the lock. How a
    /// wait ended, by an approval or by wrong codes, is told instead of the
    /// change of list it makes.
    private func transact<Value>(_ body: (TimeInterval, inout Effects) -> Value) -> Value {
        var effects = Effects()
        lock.lock()
        let current = now()
        expire(at: current, &effects)
        let value = body(current, &effects)
        let change = effects.ended ?? (effects.changed ? .list : nil)
        let hook = change == nil ? nil : self.hook
        lock.unlock()
        // The hook first: it queues the terminal's push, which the time
        // limit's answer then waits behind; a log line writes to a file.
        if let change { hook?(change) }
        effects.lines.forEach(log)
        return value
    }

    /// The time limits, checked on every call so none depends on a timer.
    private func expire(at current: TimeInterval, _ effects: inout Effects) {
        if let waiting = waiter,
           current - waiting.enteredAt >= TimeInterval(TimingConstants.oauthApprovalWaitSeconds) {
            endWait(&effects, at: current, why: "auth approve waited its whole time")
        }
        let lifetime = TimeInterval(TimingConstants.oauthApprovalLifetimeSeconds)
        let (kept, expired) = (pending.filter { current - $0.openedAt < lifetime },
                               pending.filter { current - $0.openedAt >= lifetime })
        if !expired.isEmpty {
            expired.forEach { record($0, approved: false, at: current) }
            pending = kept
            effects.changed = true
        }
        // An approval is kept briefly: until its page collects it no grant
        // exists, so the owner can neither see it nor revoke it.
        answered = answered.filter {
            let collect = $0.value.approved
                ? TimingConstants.oauthApprovalCollectApprovedSeconds
                : TimingConstants.oauthApprovalCollectDroppedSeconds
            return current - $0.value.at < TimeInterval(collect)
        }
    }

    /// Nobody is there to judge a request any more: each one that waited is refused.
    private func endWait(_ effects: inout Effects, at current: TimeInterval, why: String) {
        waiter = nil
        if !pending.isEmpty {
            pending.forEach { record($0, approved: false, at: current) }
            pending = []
            effects.changed = true
        }
        effects.lines.append("approval: \(why)")
    }

    /// Keep the answer of `request` for its page, for its browser alone.
    private func record(_ request: Pending, approved: Bool, at time: TimeInterval) {
        answered[request.handle] = Answered(request: request.request, browserHash: request.browserHash,
                                            approved: approved, at: time)
    }

    /// A code no waiting request has.
    private func freshCode() -> String {
        var bytes: [UInt8] = []
        while true {
            let code = ApprovalCode.draw(length: TimingConstants.oauthApprovalCodeLength) {
                if bytes.isEmpty { bytes = randomBytes(TimingConstants.oauthApprovalCodeLength).reversed() }
                return bytes.popLast() ?? 0
            }
            if !pending.contains(where: { $0.code == code }) { return code }
        }
    }

    /// Whether two values are equal, in a time that does not say where they differ.
    private static func same(_ stored: String, _ presented: String) -> Bool {
        ServeToken.matches(presented: presented, expected: stored)
    }

    private static func printable(_ text: String) -> String {
        TerminalText.clean(text, max: TimingConstants.oauthApprovalMaxFieldCharacters)
    }
}
