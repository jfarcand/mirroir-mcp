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
// ABOUTME: Asks the owner before an app of askApps opens, and remembers what they answered, in memory alone.
// ABOUTME: Only an agent on this Mac may cause the question; for any other caller the app stays closed.

import Foundation
import HelperLib

/// An agent running on this Mac, for whom the owner may be asked.
struct LocalAsker: Hashable, Sendable {
    /// What its program calls itself, made safe to show; nil when it gave no name.
    let client: String?
    /// Tells its session from others: an approval for a session is not another's.
    let session: String

    /// The longest client name shown.
    static let longestName = 40

    /// `name` as the dialog may show it: one line, no invisible or direction
    /// marks that could disguise it, and short. Nil when nothing is left.
    static func shownName(_ name: String?) -> String? {
        guard let name else { return nil }
        let visible = name.unicodeScalars.map { scalar -> Character in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: return " "
            default: return Character(scalar)
            }
        }
        let words = String(visible).split(separator: " ").joined(separator: " ")
        return words.isEmpty ? nil : String(words.prefix(longestName))
    }
}

/// The owner's answers about the apps of `askApps`. Nothing is written to
/// `permissions.json`: an approval ends with its call or its session.
final class AppApprovals: @unchecked Sendable {
    // @unchecked Sendable: `sessions`, `refusals`, `unanswered` and `answered` are under `lock`.

    /// How long a question waits for an answer.
    static let answerSeconds = 60
    /// How long after Don't Allow the same agent is refused without a question.
    static let refusalSeconds: TimeInterval = 300
    /// How many questions in a row an agent may leave unanswered. After them
    /// it is refused for `refusalSeconds`: nobody is at the Mac, and each open
    /// question holds every input to the phone.
    static let unansweredLimit = 2
    /// The least time between an answer and the next question: it shows in the
    /// same place, so the second click of a double click would answer it.
    static let secondsBetweenQuestions: TimeInterval = 1
    /// How often a waiting call reports progress, so its client does not give up on it.
    static let progressSeconds = 5

    /// One tool call, for which an app may be allowed once.
    final class Scope: @unchecked Sendable {
        // @unchecked Sendable: `once` is under `lock`.
        let approvals: AppApprovals
        let asker: LocalAsker
        let call: MCPCallControl
        private let lock = NSLock()
        private var once: Set<String> = []

        init(approvals: AppApprovals, asker: LocalAsker, call: MCPCallControl) {
            self.approvals = approvals
            self.asker = asker
            self.call = call
        }

        func allowOnce(_ key: String) { lock.withLock { _ = once.insert(key) } }
        func allowsOnce(_ key: String) -> Bool { lock.withLock { once.contains(key) } }
    }

    /// The call being served on this thread, when an agent on this Mac made it.
    @TaskLocal static var scope: Scope?

    private struct Entry: Hashable {
        let session: String
        let app: String
    }

    private let asking: any AppApprovalAsking
    private let lockPath: @Sendable () -> String
    private let now: @Sendable () -> Date
    private let pause: @Sendable (TimeInterval) -> Void
    private let lock = NSLock()
    private var sessions: Set<Entry> = []
    private var refusals: [Entry: Date] = [:]
    /// How many questions in a row each session left unanswered, and when the last one ended.
    private var unanswered: [String: (count: Int, last: Date)] = [:]
    /// When the last question ended.
    private var answered = Date.distantPast

    init(asking: any AppApprovalAsking = MacApprovalDialog(),
         lockPath: @escaping @Sendable () -> String = { OpenQuestion.path },
         now: @escaping @Sendable () -> Date = { Date() },
         pause: @escaping @Sendable (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) {
        self.asking = asking
        self.lockPath = lockPath
        self.now = now
        self.pause = pause
    }

    /// Whether the owner allowed `app` for the call on this thread, or for its session.
    static func allows(_ app: String) -> Bool {
        guard let scope else { return false }
        let entry = Entry(session: scope.asker.session, app: AppNameKey.key(app))
        return scope.allowsOnce(entry.app)
            || scope.approvals.lock.withLock { scope.approvals.sessions.contains(entry) }
    }

    /// Ask the owner whether the call on this thread may open `app`, spelled as
    /// `askApps` spells it. Nil when they allow it, else why it stays closed.
    static func refusal(app: String) -> String? {
        guard let scope else {
            return "App '\(app)' is in askApps: the owner is asked on the Mac before it opens, and only for "
                + "an agent running on that Mac. It was not opened. " + AgentInstruction.userDecides
        }
        return scope.approvals.refusal(app: app, scope: scope)
    }

    private func refusal(app: String, scope: Scope) -> String? {
        let entry = Entry(session: scope.asker.session, app: AppNameKey.key(app))
        if let refused = lock.withLock({ refusals[entry] }), now().timeIntervalSince(refused) < Self.refusalSeconds {
            return Self.saidNo(app)
        }
        if let silence = lock.withLock({ unanswered[entry.session] }), silence.count >= Self.unansweredLimit,
           now().timeIntervalSince(silence.last) < Self.refusalSeconds {
            return "App '\(app)' was not opened and the owner was not asked: the last \(silence.count) questions on "
                + "the Mac went unanswered, so none is shown for \(Self.minutes) minutes. "
                + AgentInstruction.waitForUser
        }
        guard let question = OpenQuestion.open(at: lockPath()) else {
            return "App '\(app)' was not opened: the owner is answering another question on the Mac. "
                + AgentInstruction.waitForUser
        }
        let wait = Self.secondsBetweenQuestions - now().timeIntervalSince(lock.withLock { answered })
        if wait > 0 { pause(wait) }
        let answer = withExtendedLifetime(question) { ask(app: app, scope: scope) }
        let ended = now()
        lock.withLock { answered = ended }
        count(answer, session: entry.session, cancelled: scope.call.isCancelled, at: ended)
        DebugLog.persist("askApps", "\(app): \(answer)")
        switch answer {
        case .once:
            scope.allowOnce(entry.app)
            return nil
        case .session:
            lock.withLock { _ = sessions.insert(entry) }
            return nil
        case .refused:
            lock.withLock { refusals[entry] = ended }
            return Self.saidNo(app)
        case .unanswered:
            return "App '\(app)' was not opened: nobody answered the question on the Mac within "
                + "\(Self.answerSeconds) seconds. " + AgentInstruction.waitForUser
        case .notShown(let reason):
            return "App '\(app)' was not opened: the question to the owner could not be shown on the Mac "
                + "(\(reason)). " + AgentInstruction.waitForUser
        }
    }

    /// Keep how many questions in a row `session` left unanswered. One its
    /// call withdrew says nothing about whether the owner is there.
    private func count(_ answer: AppApprovalAnswer, session: String, cancelled: Bool, at ended: Date) {
        lock.withLock {
            switch answer {
            case .unanswered where cancelled:
                break
            case .unanswered:
                let earlier = unanswered[session].flatMap {
                    ended.timeIntervalSince($0.last) < Self.refusalSeconds ? $0.count : nil
                } ?? 0
                unanswered[session] = (earlier + 1, ended)
            case .once, .session, .refused:
                unanswered[session] = nil
            case .notShown:
                break
            }
        }
    }

    private func ask(app: String, scope: Scope) -> AppApprovalAnswer {
        let ticker = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        let started = DispatchTime.now()
        ticker.schedule(deadline: started, repeating: .seconds(Self.progressSeconds))
        ticker.setEventHandler { [call = scope.call] in
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1e9
            call.report(progress: elapsed, total: Double(Self.answerSeconds),
                        message: "Waiting for the owner to answer on the Mac: may \(app) open?")
        }
        ticker.resume()
        defer { ticker.cancel() }
        return asking.ask(
            AppApprovalQuestion(app: app, client: scope.asker.client, seconds: Self.answerSeconds), call: scope.call)
    }

    private static var minutes: Int { Int(refusalSeconds / 60) }

    private static func saidNo(_ app: String) -> String {
        "App '\(app)' was not opened: the owner answered Don't Allow on the Mac. Do not ask again or open it "
            + "another way unless the user tells you to; for \(minutes) minutes the question is not shown again."
    }
}
