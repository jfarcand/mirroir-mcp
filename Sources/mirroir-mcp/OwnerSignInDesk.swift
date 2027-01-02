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
// ABOUTME: Where a browser waits to be signed in as the owner, until the code the Mac shows for it is typed there.
// ABOUTME: Apart from the applications' desk: its places, codes and wrong tries are its own. Nothing is written to disk.

import Foundation
import HelperLib

/// A browser that asks to sign in as the owner, as the Mac lists it.
struct OwnerSignInWaiting: Codable, Equatable, Sendable {
    let id: UUID
    let since: Date
    /// What the browser says it is.
    let browser: String
    /// Where it asks from, as the relay reported it.
    let address: String
}

/// Session accumulator: all state is under `lock`, and nothing is called while it is held.
final class OwnerSignInDesk: @unchecked Sendable {

    /// Names one open window, or one command that waits.
    struct WindowID: Hashable, Sendable {
        fileprivate let value: UInt64
    }

    /// A browser with the code to type in it, for an open window only.
    struct Shown: Equatable, Sendable {
        let waiting: OwnerSignInWaiting
        let code: String
    }

    enum Standing: Equatable, Sendable {
        case waiting
        /// It waited too long, was refused, or had too many wrong codes.
        case over
        case none
    }

    enum Submitted: Equatable, Sendable {
        case matched(browser: String)
        case wrong
        case over
        case none
    }

    private struct Request {
        let waiting: OwnerSignInWaiting
        let code: String
        let browserHash: String
        let addressKey: String
        let openedAt: TimeInterval
        var wrongCodes = 0
    }

    private struct Tally {
        var count = 0
        let since: TimeInterval
    }

    private let now: @Sendable () -> Date
    private let uptime: @Sendable () -> TimeInterval
    private let randomBytes: @Sendable (Int) -> [UInt8]

    private let lock = NSLock()
    /// Oldest first.
    private var requests: [Request] = []
    private var over: [String: TimeInterval] = [:]
    private var wrongCodes: [String: Tally] = [:]
    private var windows: Set<WindowID> = []
    private var nextWindow: UInt64 = 0

    init(now: @escaping @Sendable () -> Date = { Date() },
         uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         randomBytes: @escaping @Sendable (Int) -> [UInt8] = { OAuthSecret.randomBytes($0) }) {
        self.now = now
        self.uptime = uptime
        self.randomBytes = randomBytes
    }

    // MARK: - The browser's side

    /// The browser `browserHash` pressed Sign in. False when there is no place for it.
    func ask(browserHash: String, label: String, address: String) -> Bool {
        transact { current in
            if requests.contains(where: { $0.browserHash == browserHash }) { return true }
            let key = OAuthRateLimiter.addressKey(address)
            guard (wrongCodes[key]?.count ?? 0) < TimingConstants.oauthApprovalMaxWrongCodesPerAddress else {
                return false
            }
            switch ApprovalPlaces.decide(newcomer: key, holders: requests.map(\.addressKey),
                                         total: TimingConstants.oauthApprovalMaxPending,
                                         perAddress: TimingConstants.oauthApprovalMaxPendingPerAddress) {
            case .refuse: return false
            case .evict(let index): over[requests.remove(at: index).browserHash] = current
            case .take: break
            }
            over[browserHash] = nil
            requests.append(Request(
                waiting: OwnerSignInWaiting(id: UUID(), since: now(), browser: label, address: address),
                code: freshCode(), browserHash: browserHash, addressKey: key, openedAt: current))
            return true
        }
    }

    func standing(of browserHash: String) -> Standing {
        transact { _ in
            if requests.contains(where: { $0.browserHash == browserHash }) { return .waiting }
            return over[browserHash] == nil ? .none : .over
        }
    }

    /// The browser `browserHash` typed `typed`. A code works only while the Mac shows it.
    func submit(browserHash: String, typed: String) -> Submitted {
        transact { current in
            guard let index = requests.firstIndex(where: { $0.browserHash == browserHash }) else {
                return over[browserHash] == nil ? .none : .over
            }
            if let code = ApprovalCode.normalized(typed, length: TimingConstants.oauthApprovalCodeLength),
               ServeToken.matches(presented: code, expected: requests[index].code), !windows.isEmpty {
                return .matched(browser: requests.remove(at: index).waiting.browser)
            }
            let key = requests[index].addressKey
            requests[index].wrongCodes += 1
            wrongCodes[key, default: Tally(since: current)].count += 1
            if wrongCodes[key]?.count ?? 0 >= TimingConstants.oauthApprovalMaxWrongCodesPerAddress {
                drop(at: current) { $0.addressKey == key }
                return .over
            }
            guard requests[index].wrongCodes < TimingConstants.oauthApprovalMaxWrongCodes else {
                drop(at: current) { $0.browserHash == browserHash }
                return .over
            }
            return .wrong
        }
    }

    // MARK: - The Mac's side

    /// From now on, and until it is closed, the codes work.
    func open() -> WindowID {
        transact { _ in
            nextWindow += 1
            let id = WindowID(value: nextWindow)
            windows.insert(id)
            return id
        }
    }

    func close(_ id: WindowID) { transact { _ in _ = windows.remove(id) } }

    /// Who waits, each with its code; nobody once the window `id` is closed.
    func shown(in id: WindowID) -> [Shown] {
        transact { _ in windows.contains(id) ? requests.map { Shown(waiting: $0.waiting, code: $0.code) } : [] }
    }

    /// Who waits, without the codes.
    func waiting() -> [OwnerSignInWaiting] { transact { _ in requests.map(\.waiting) } }

    /// Refuse the request `id`, and no other. False when it no longer waits.
    func refuse(_ id: UUID) -> Bool {
        transact { current in
            guard requests.contains(where: { $0.waiting.id == id }) else { return false }
            drop(at: current) { $0.waiting.id == id }
            return true
        }
    }

    /// Forget what ran out of time. Returns whether anyone stopped waiting.
    func tick() -> Bool {
        let before = lock.withLock { requests.count }
        return transact { _ in requests.count } != before
    }

    // MARK: - Under `lock`

    private func transact<Value>(_ body: (TimeInterval) -> Value) -> Value {
        lock.withLock {
            let current = uptime()
            drop(at: current) { current - $0.openedAt >= TimeInterval(TimingConstants.oauthApprovalLifetimeSeconds) }
            over = over.filter { current - $0.value < TimeInterval(TimingConstants.oauthApprovalCollectDroppedSeconds) }
            wrongCodes = wrongCodes.filter {
                current - $0.value.since < TimeInterval(TimingConstants.oauthApprovalWrongCodeWindowSeconds)
            }
            return body(current)
        }
    }

    private func drop(at current: TimeInterval, where matches: (Request) -> Bool) {
        requests.filter(matches).forEach { over[$0.browserHash] = current }
        requests.removeAll(where: matches)
        // A page whose answer is forgotten gets the first page, which is as good.
        while over.count > TimingConstants.oauthApprovalMaxAnswered,
              let oldest = over.min(by: { $0.value < $1.value })?.key { over[oldest] = nil }
    }

    /// A code no waiting browser has.
    private func freshCode() -> String {
        while true {
            let code = ApprovalCode.draw(length: TimingConstants.oauthApprovalCodeLength) {
                randomBytes(1).first ?? UInt8.max
            }
            if !requests.contains(where: { $0.code == code }) { return code }
        }
    }
}
