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
// ABOUTME: Asks the owner through the menu bar app's window when that app runs, and through macOS's own dialog when not.
// ABOUTME: Once the app has the question no dialog follows, so the owner never sees two.

import Darwin
import HelperLib

/// The server's end of the ask socket.
struct AppAskClient: AppApprovalAsking {
    /// Where the menu bar app listens.
    var path: @Sendable () -> String = { AppAsk.path }
    /// Asks when no app listens.
    var dialog: any AppApprovalAsking = MacApprovalDialog()

    func ask(_ question: AppApprovalQuestion, call: MCPCallControl) -> AppApprovalAnswer {
        guard let descriptor = try? ApprovalSocket.connect(to: path()) else { return dialog.ask(question, call: call) }
        let connection = LocalSocketConnection(descriptor: descriptor)
        // Its end closes the window, answered or not.
        defer { connection.end() }
        do {
            try connection.write(AppAsk.Question(app: question.app, client: question.client, seconds: question.seconds))
        } catch {
            return dialog.ask(question, call: call)
        }
        ApprovalSocket.setTimeout(SO_RCVTIMEO, on: descriptor, seconds: question.seconds)
        call.onCancel { connection.end() }
        var reader = ApprovalSocket.LineReader(descriptor: descriptor, maxLineBytes: AppAsk.maxLineBytes)
        if let reply = try? reader.next(AppAsk.Reply.self) {
            switch reply.answer {
            case .once: return .once
            case .session: return .session
            case .refused: return .refused
            }
        }
        return !call.isCancelled && connection.isClosedByPeer ? .refused : .unanswered
    }
}
