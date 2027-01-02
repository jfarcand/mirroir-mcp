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
// ABOUTME: Runs `share admit` on the real terminal: one thread reads the keyboard, one reads serve's replies.
// ABOUTME: Thin: it feeds both as events to ShareAdmitPrompt, which owns every string and every decision.

import Darwin
import Foundation

enum ShareAdmitTerminal {

    /// - Throws: `ShareCommand.Failure` when nobody of that name is there, or why serve could not be used.
    static func run(name: String, directory: String,
                    readLine: @escaping @Sendable () -> String? = { Swift.readLine(strippingNewline: true) },
                    show: @escaping (String) -> Void = { print($0); fflush(stdout) },
                    discardTyped: @escaping () -> Void = { tcflush(STDIN_FILENO, TCIFLUSH) }) throws -> Int32 {
        let control = ShareOwnerControl(directory: directory)
        let share = try ShareCommand.live(name, in: control)
        let client = ShareSocketClient(directory: directory)
        let channel: ShareSocketClient.Channel
        do {
            channel = try client.open(.admit(share.id))
        } catch ApprovalSocketError.noServe {
            throw ShareCommand.Failure.refused(ShareOwnerService.needsServe)
        }
        defer { channel.close() }
        let inbox = TerminalInbox<ShareAdmitPrompt.Event>()
        inbox.fill(named: "mirroir.share.admit.replies", endingWith: .channelClosed,
                   reading: { try? channel.next() }, as: { .reply($0) })
        inbox.fill(named: "mirroir.share.admit.keyboard", endingWith: .inputClosed, reading: readLine, as: { .line($0) })
        return ShareAdmitPrompt.run(share, ShareAdmitPrompt.Terminal(
            next: inbox.take, show: show, discardTyped: discardTyped,
            look: { try? ShareCommand.view(control).list.shares.first { $0.id == share.id } },
            refuse: { _ = try? client.perform(.refuse($0)) }))
    }
}
