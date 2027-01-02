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
// ABOUTME: Who may open the loopback viewer: a browser that came with a one-time link, or one the owner allowed on the Mac.
// ABOUTME: Each gets a token for the viewer alone, kept as a hash in memory: it opens no MCP endpoint and ends with serve.

import Foundation
import HelperLib

/// The browsers let into the loopback viewer by one running serve.
///
/// Session accumulator: everything mutable is under `lock`. The question to
/// the owner runs on a thread of its own, never on a listener's queue.
final class ViewerAccess: @unchecked Sendable {

    /// Where a browser's request stands.
    enum State: String, Sendable {
        case waiting, allowed, refused, unanswered
    }

    /// The answer to a browser that asks to be let in.
    enum Asked: Equatable, Sendable {
        /// The owner is being asked. The page shows `number`, and so does the question.
        case asking(token: String, number: String)
        /// Nobody was asked, for this reason.
        case notAsked(String)
    }

    /// Browsers let in at once; past it, the one let in first is forgotten.
    static let maxAllowed = 32
    /// A page that has not asked for its answer for this long is gone, and its question is withdrawn.
    static let abandonedSeconds: TimeInterval = 5
    /// Digits of the number shown on both sides.
    private static let numberDigits = 4

    private struct Entry {
        var state: State
        /// When its page last asked for its answer.
        var seen: Date
        let order: UInt64
    }

    private let serveToken: String
    private let asking: any ViewerApprovalAsking
    private let lockPath: @Sendable () -> String
    private let now: @Sendable () -> Date
    private let pause: @Sendable (TimeInterval) -> Void
    private let makeToken: @Sendable () -> String

    private let lock = NSLock()
    /// By the SHA-256 of each token.
    private var entries: [String: Entry] = [:]
    private var orders: UInt64 = 0
    /// Codes used, by their SHA-256, each until it would have expired.
    private var used: [String: Date] = [:]
    private var questionOpen = false
    private var quietUntil = Date.distantPast
    /// How many questions in a row nobody answered.
    private var unanswered = 0

    init(serveToken: String, asking: any ViewerApprovalAsking = MacApprovalDialog(),
         lockPath: @escaping @Sendable () -> String = { OpenQuestion.path },
         now: @escaping @Sendable () -> Date = { Date() },
         pause: @escaping @Sendable (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
         makeToken: @escaping @Sendable () -> String = { OAuthSecret.base64URL(OAuthSecret.randomBytes(OAuthSecret.byteCount)) }) {
        self.serveToken = serveToken
        self.asking = asking
        self.lockPath = lockPath
        self.now = now
        self.pause = pause
        self.makeToken = makeToken
    }

    // MARK: - Let in

    /// Trade a one-time link's code for a viewer token; nil when the code is wrong, expired or used.
    func redeem(_ code: String) -> String? {
        let current = now()
        guard let expiry = ViewerLink.expiry(of: code, serveToken: serveToken, now: current) else { return nil }
        let token = makeToken()
        return lock.withLock {
            used = used.filter { $0.value > current }
            guard used.updateValue(expiry, forKey: OAuthSecret.hash(code)) == nil else { return nil }
            insert(token, .allowed, at: current)
            return token
        }
    }

    /// Whether `token` opens the viewer now.
    func admits(_ token: String?) -> Bool {
        guard let token else { return false }
        return lock.withLock { entries[OAuthSecret.hash(token)]?.state == .allowed }
    }

    /// Where the request of `token` stands; nil for a token this serve does not know.
    /// An answer other than yes is told once.
    func state(of token: String) -> State? {
        let key = OAuthSecret.hash(token)
        return lock.withLock {
            guard let state = entries[key]?.state else { return nil }
            switch state {
            case .waiting: entries[key]?.seen = now()
            case .allowed: break
            case .refused, .unanswered: entries[key] = nil
            }
            return state
        }
    }

    /// Forget `token`: its browser signed out.
    func end(_ token: String) {
        lock.withLock { entries[OAuthSecret.hash(token)] = nil }
    }

    // MARK: - Ask the owner

    /// Ask the owner, on the Mac, to let one browser in. Returns at once; `state` gives the answer.
    func ask() -> Asked {
        let current = now()
        let (token, number) = (makeToken(), Self.number())
        let key = OAuthSecret.hash(token)
        let refusal: String? = lock.withLock {
            if questionOpen { return "Another window on the Mac waits for an answer. Answer it, then try again." }
            guard current >= quietUntil else {
                return "The Mac does not ask again for a few minutes. Choose \u{201C}\(MenuBarText.watch)\u{201D} in the "
                    + "mirroir menu, or run mirroir-mcp \(ViewerCommand.commandName)."
            }
            questionOpen = true
            entries = entries.filter { $0.value.state == .allowed }
            insert(token, .waiting, at: current)
            return nil
        }
        if let refusal { return .notAsked(refusal) }
        guard let question = OpenQuestion.open(at: lockPath()) else {
            lock.withLock {
                questionOpen = false
                entries[key] = nil
            }
            return .notAsked("Another window on the Mac waits for an answer. Answer it, then try again.")
        }
        let thread = Thread { self.askOwner(number: number, key: key, holding: question) }
        thread.name = "mirroir.viewer.ask"
        thread.start()
        return .asking(token: token, number: number)
    }

    /// Ask, holding the Mac-wide question lock, and record the answer. Blocks: runs on its own thread.
    private func askOwner(number: String, key: String, holding question: OpenQuestion) {
        // The second click of a double click on the page must not land on the question.
        pause(AppApprovals.secondsBetweenQuestions)
        let answer = withExtendedLifetime(question) { self.showQuestion(number: number, key: key) }
        settle(answer, key: key)
    }

    /// Show the question until it is answered, or its page is gone.
    private func showQuestion(number: String, key: String) -> ViewerApprovalAnswer {
        let call = MCPCallControl()
        let watch = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        watch.schedule(deadline: .now() + 1, repeating: 1)
        watch.setEventHandler { [self] in
            if isAbandoned(key) { call.cancel(reason: "the page was closed") }
        }
        watch.resume()
        defer { watch.cancel() }
        let answer = asking.ask(ViewerApprovalQuestion(number: number, seconds: AppApprovals.answerSeconds), call: call)
        // A yes counts only for a page still there to use it.
        return call.isCancelled ? .withdrawn : answer
    }

    private func isAbandoned(_ key: String) -> Bool {
        lock.withLock {
            guard let entry = entries[key] else { return true }
            return now().timeIntervalSince(entry.seen) > Self.abandonedSeconds
        }
    }

    private func settle(_ answer: ViewerApprovalAnswer, key: String) {
        DebugLog.persist("viewer", "a browser asked to watch: \(answer)")
        let ended = now()
        lock.withLock {
            questionOpen = false
            switch answer {
            case .allowed:
                unanswered = 0
                entries[key]?.state = .allowed
            case .refused:
                unanswered = 0
                quietUntil = ended.addingTimeInterval(AppApprovals.refusalSeconds)
                entries[key]?.state = .refused
            case .unanswered:
                unanswered += 1
                if unanswered >= AppApprovals.unansweredLimit {
                    unanswered = 0
                    quietUntil = ended.addingTimeInterval(AppApprovals.refusalSeconds)
                }
                entries[key]?.state = .unanswered
            case .withdrawn:
                entries[key] = nil
            case .notShown:
                entries[key]?.state = .unanswered
            }
        }
    }

    // MARK: - Under the lock

    private func insert(_ token: String, _ state: State, at current: Date) {
        orders += 1
        entries[OAuthSecret.hash(token)] = Entry(state: state, seen: current, order: orders)
        let allowed = entries.filter { $0.value.state == .allowed }
        if allowed.count > Self.maxAllowed, let oldest = allowed.min(by: { $0.value.order < $1.value.order }) {
            entries[oldest.key] = nil
        }
    }

    private static func number() -> String {
        (0..<numberDigits).map { _ in String(Int.random(in: 0...9)) }.joined()
    }
}
