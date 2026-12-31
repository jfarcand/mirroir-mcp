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
// ABOUTME: The menu bar app's end of the ask socket: hands each question over, and says when its server gave up on it.
// ABOUTME: Whatever ends a question without an answer, the app quitting included, ends its connection: a refusal.

import Darwin
import Foundation
import HelperLib

/// One question to the owner, open until it is answered or its connection ends.
final class AppAskRequest: Sendable {
    /// The question, its names made safe to show.
    let question: AppAsk.Question
    fileprivate let connection: LocalSocketConnection

    fileprivate init(question: AppAsk.Question, connection: LocalSocketConnection) {
        self.question = question
        self.connection = connection
    }

    /// Send the owner's answer. The first counts.
    func answer(_ answer: AppAsk.Answer) {
        do { try connection.write(AppAsk.Reply(answer: answer)) } catch {
            DebugLog.persist("menu", "answer \(answer.rawValue) for \(question.app) not sent: \(error.localizedDescription)")
        }
        connection.end()
    }
}

/// Listens on the ask socket while the menu bar app runs.
final class AppAskListener: @unchecked Sendable {
    // @unchecked Sendable: `open` is under `lock`; the closures are set at init.

    /// How long a connection may take to send its question.
    private static let questionSeconds = 5

    private let listener: LocalSocketListener
    private let asked: @Sendable (AppAskRequest) -> Void
    private let ended: @Sendable (AppAskRequest) -> Void
    private let lock = NSLock()
    private var open: [ObjectIdentifier: LocalSocketConnection] = [:]

    /// - Parameters:
    ///   - asked: Called with each question, on a thread of its own.
    ///   - ended: Called once its connection is over, answered or not.
    init(path: String = AppAsk.path, asked: @escaping @Sendable (AppAskRequest) -> Void,
         ended: @escaping @Sendable (AppAskRequest) -> Void) {
        listener = LocalSocketListener(path: path, label: "mirroir.menubar.ask")
        self.asked = asked
        self.ended = ended
    }

    /// - Throws: `ApprovalSocketError`; `.inUse` while another menu bar app listens.
    func start() throws {
        try listener.open()
        listener.accept { [weak self] in self?.serve(LocalSocketConnection(descriptor: $0)) }
    }

    /// Stop listening and end the open questions.
    func stop() {
        listener.stop()
        lock.withLock { Array(open.values) }.forEach { $0.end() }
    }

    private func serve(_ connection: LocalSocketConnection) {
        lock.withLock { open[ObjectIdentifier(connection)] = connection }
        let thread = Thread { [self] in
            converse(over: connection)
            connection.end()
            lock.withLock { _ = open.removeValue(forKey: ObjectIdentifier(connection)) }
        }
        thread.name = "mirroir.menubar.ask"
        thread.start()
    }

    /// Hand over the connection's question, then wait for its end.
    private func converse(over connection: LocalSocketConnection) {
        ApprovalSocket.setTimeout(SO_RCVTIMEO, on: connection.descriptor, seconds: Self.questionSeconds)
        var reader = ApprovalSocket.LineReader(descriptor: connection.descriptor, maxLineBytes: AppAsk.maxLineBytes)
        guard let asks = try? reader.next(AppAsk.Question.self), let app = LocalAsker.shownName(asks.app),
              asks.seconds > 0 else { return }
        let seconds = min(asks.seconds, AppApprovals.answerSeconds)
        let request = AppAskRequest(
            question: .init(app: app, client: LocalAsker.shownName(asks.client), seconds: seconds), connection: connection)
        asked(request)
        // The server says nothing more: this read ends with the connection, or with the time it said it waits.
        ApprovalSocket.setTimeout(SO_RCVTIMEO, on: connection.descriptor, seconds: seconds + Self.questionSeconds)
        _ = try? reader.next(AppAsk.Question.self)
        ended(request)
    }
}
