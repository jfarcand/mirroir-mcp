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
// ABOUTME: Where a guest's browser waits to be let in: one request per share, with a mark to say and a code to type.
// ABOUTME: A code works only while the owner has the window for that share open. Nothing here is written to disk.

import Foundation
import HelperLib

/// A browser that asks to be let in, as the owner sees it on a list.
struct GuestWaiting: Codable, Equatable, Sendable {
    let id: UUID
    let since: Date
    /// What the browser says it is.
    let browser: String
    /// Where it asks from, as the relay reported it.
    let address: String
}

/// Why nobody can join with the last link of a share.
enum GuestTrouble: Codable, Equatable, Sendable {
    case twoBrowsers([GuestWaiting])
    case tooManyWrongCodes
    case refused
}

/// Where a guest's browser stands.
enum GuestStanding: Equatable, Sendable {
    /// It shows `mark` and a field for the code.
    case waiting(mark: String, wrongCode: Bool)
    /// It waited too long. Pressing Continue asks again, with the same link.
    case asleep
    case tooManyWrongCodes
    case twoBrowsers
    /// Not waiting here, or refused, which it is not told.
    case none
}

/// Session accumulator: all state is under `lock`, and nothing is called while
/// it is held. What a call leaves to do to the share itself is returned.
final class GuestAdmissionDesk: @unchecked Sendable {

    /// Names one open "Let … in" window.
    struct WindowID: Hashable, Sendable {
        fileprivate let value: UInt64
    }

    /// What the owner compares and reads out, for an open window only.
    struct Shown: Equatable, Sendable {
        let waiting: GuestWaiting
        let mark: String
        let code: String
        let wrongCodes: Int
    }

    /// What asking did.
    enum Asked: Equatable, Sendable {
        case waits(isNew: Bool)
        /// Another browser was waiting. The link must be cancelled.
        case twoBrowsers
        /// The link was cancelled here.
        case linkIsDead
    }

    /// What a typed code did.
    enum Submitted: Equatable, Sendable {
        /// Let the browser in, then say how it went with `settle`.
        case matched(share: ShareID, link: String, label: String)
        case wrong(share: ShareID)
        /// One wrong code too many. The link must be cancelled.
        case tooMany(share: ShareID, link: String)
        /// It waited too long; the link is still to be checked before it asks again.
        case asleep(share: ShareID, link: String)
        case notWaiting
    }

    private struct Request {
        let waiting: GuestWaiting
        let link: String
        let browserHash: String
        let mark: String
        let code: String
        let openedAt: TimeInterval
    }

    private struct Sleeping {
        let share: ShareID
        let link: String
        let at: TimeInterval
    }

    private struct Told {
        let standing: GuestStanding
        let at: TimeInterval
    }

    private let now: @Sendable () -> Date
    private let uptime: @Sendable () -> TimeInterval
    private let randomBytes: @Sendable (Int) -> [UInt8]

    private let lock = NSLock()
    private var requests: [ShareID: Request] = [:]
    /// By browser: the requests that waited too long.
    private var sleeping: [String: Sleeping] = [:]
    /// By browser: what its page says next, after its request ended.
    private var told: [String: Told] = [:]
    private var troubles: [ShareID: GuestTrouble] = [:]
    private var windows: [WindowID: ShareID] = [:]
    private var nextWindow: UInt64 = 0
    /// Wrong codes by link, so that asking again brings no fresh tries.
    private var wrongCodes: [String: Int] = [:]
    /// Links cancelled here, whatever became of saving it.
    private var deadLinks: Set<String> = []

    init(now: @escaping @Sendable () -> Date = { Date() },
         uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         randomBytes: @escaping @Sendable (Int) -> [UInt8] = { OAuthSecret.randomBytes($0) }) {
        self.now = now
        self.uptime = uptime
        self.randomBytes = randomBytes
    }

    // MARK: - The guest's side

    /// The browser `browserHash` pressed Continue on the link `link` of `share`.
    func ask(share: ShareID, link: String, browserHash: String, label: String, address: String) -> Asked {
        transact { current in
            guard !deadLinks.contains(link) else { return .linkIsDead }
            if let other = requests[share] {
                guard other.browserHash != browserHash || other.link != link else { return .waits(isNew: false) }
                // The same browser with a newer link asks again; another browser means two people have a link.
                if other.browserHash != browserHash {
                    let second = GuestWaiting(id: UUID(), since: now(), browser: label, address: address)
                    requests[share] = nil
                    troubles[share] = .twoBrowsers([other.waiting, second])
                    for browser in [other.browserHash, browserHash] { tell(browser, .twoBrowsers, at: current) }
                    deadLinks.formUnion([other.link, link])
                    return .twoBrowsers
                }
            }
            // A browser waits for one share at a time: the last it asked for.
            for (id, request) in requests where request.browserHash == browserHash { requests[id] = nil }
            sleeping[browserHash] = nil
            told[browserHash] = nil
            troubles[share] = nil
            requests[share] = Request(
                waiting: GuestWaiting(id: UUID(), since: now(), browser: label, address: address), link: link,
                browserHash: browserHash, mark: GuestCode.mark(nextByte: nextByte),
                code: GuestCode.draw(nextByte: nextByte), openedAt: current)
            return .waits(isNew: true)
        }
    }

    /// What the page of the browser `browserHash` shows.
    func standing(of browserHash: String) -> GuestStanding {
        transact { _ in
            if let request = requests.values.first(where: { $0.browserHash == browserHash }) {
                return .waiting(mark: request.mark, wrongCode: false)
            }
            if sleeping[browserHash] != nil { return .asleep }
            return told[browserHash]?.standing ?? .none
        }
    }

    /// The browser `browserHash` typed `typed`. A right code with no window
    /// open is a wrong one: the owner was shown none to read out.
    func submit(browserHash: String, typed: String) -> Submitted {
        transact { current in
            guard let (share, request) = requests.first(where: { $0.value.browserHash == browserHash }) else {
                return sleeping[browserHash].map { .asleep(share: $0.share, link: $0.link) } ?? .notWaiting
            }
            if let code = GuestCode.normalized(typed), ServeToken.matches(presented: code, expected: request.code),
               windows.values.contains(share) {
                requests[share] = nil
                return .matched(share: share, link: request.link, label: request.waiting.browser)
            }
            wrongCodes[request.link, default: 0] += 1
            guard wrongCodes[request.link, default: 0] >= TimingConstants.sharingMaxWrongCodes else {
                return .wrong(share: share)
            }
            requests[share] = nil
            deadLinks.insert(request.link)
            troubles[share] = .tooManyWrongCodes
            tell(browserHash, .tooManyWrongCodes, at: current)
            return .tooMany(share: share, link: request.link)
        }
    }

    // MARK: - The owner's side

    /// Open the window for `share`: from now on its code works.
    func open(_ share: ShareID) -> WindowID {
        transact { _ in
            nextWindow += 1
            let id = WindowID(value: nextWindow)
            windows[id] = share
            return id
        }
    }

    /// Close a window. Another one open for the same share keeps the code working; nobody is refused.
    func close(_ id: WindowID) {
        transact { _ in windows[id] = nil }
    }

    /// What the window `id` shows; nil when nobody waits, or the window is closed.
    func shown(in id: WindowID) -> Shown? {
        transact { _ in
            guard let share = windows[id], let request = requests[share] else { return nil }
            return Shown(waiting: request.waiting, mark: request.mark, code: request.code,
                         wrongCodes: wrongCodes[request.link] ?? 0)
        }
    }

    /// Who waits for `share`, without the mark or the code.
    func waiting(for share: ShareID) -> GuestWaiting? { transact { _ in requests[share]?.waiting } }

    /// Why the last link of `share` lets nobody in.
    func trouble(of share: ShareID) -> GuestTrouble? { transact { _ in troubles[share] } }

    /// Refuse the request `id`, and no other. Returns its share and its link, which must be cancelled.
    func refuse(_ id: UUID) -> (share: ShareID, link: String)? {
        transact { _ in
            guard let (share, request) = requests.first(where: { $0.value.waiting.id == id }) else { return nil }
            requests[share] = nil
            deadLinks.insert(request.link)
            troubles[share] = .refused
            return (share, request.link)
        }
    }

    // MARK: - The share changed

    /// A new link was made, or somebody was let in: the trouble of the one before is over.
    func linksReplaced(of share: ShareID) {
        transact { _ in forget(share) }
    }

    /// These shares are over.
    func ended(_ shares: [ShareID]) {
        transact { _ in
            shares.forEach { forget($0) }
            windows = windows.filter { !shares.contains($0.value) }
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
            expire(at: current)
            return body(current)
        }
    }

    private func expire(at current: TimeInterval) {
        let lifetime = TimeInterval(TimingConstants.sharingRequestLifetimeSeconds)
        for (share, request) in requests where current - request.openedAt >= lifetime {
            requests[share] = nil
            sleeping[request.browserHash] = Sleeping(share: share, link: request.link, at: current)
        }
        let linkLifetime = TimeInterval(TimingConstants.sharingLinkLifetimeSeconds)
        sleeping = sleeping.filter { current - $0.value.at < linkLifetime }
        told = told.filter { current - $0.value.at < linkLifetime }
    }

    private func forget(_ share: ShareID) {
        if let request = requests.removeValue(forKey: share) { wrongCodes[request.link] = nil }
        sleeping = sleeping.filter { $0.value.share != share }
        troubles[share] = nil
    }

    private func tell(_ browser: String, _ standing: GuestStanding, at current: TimeInterval) {
        told[browser] = Told(standing: standing, at: current)
    }

    private func nextByte() -> UInt8 { randomBytes(1).first ?? UInt8.max }
}
