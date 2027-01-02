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
// ABOUTME: Runs `mirroir-mcp auth approve` on the real terminal: one thread reads serve, one reads the keyboard.
// ABOUTME: Thin: it feeds both as events to ApprovalPrompt, which owns every string and every decision.

import Darwin
import Foundation

/// The terminal and socket ends of `ApprovalPrompt`, for the real command.
enum ApprovalTerminal {

    /// Wait on the serve that `opener` reaches, with the keyboard `readLine`
    /// reads and the terminal `show` writes to. With `sharing`, browsers that
    /// ask to sign in as the owner are shown too.
    ///
    /// - Returns: The command's exit code.
    static func run(opener: any ApprovalChannelOpening, sharing: ShareSocketClient? = nil,
                    readLine: @escaping @Sendable () -> String? = { Swift.readLine(strippingNewline: true) },
                    show: @escaping (String) -> Void = { print($0); fflush(stdout) },
                    discardTyped: @escaping () -> Void = { tcflush(STDIN_FILENO, TCIFLUSH) }) -> Int32 {
        let channel: any ApprovalChannel
        do {
            channel = try opener.open()
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return 1
        }
        defer { channel.close() }
        let inbox = TerminalInbox<ApprovalPrompt.Event>()
        inbox.fill(named: "mirroir.auth.approve.replies", endingWith: .channelClosed,
                   reading: { try? channel.receive() }, as: { .reply($0) })
        inbox.fill(named: "mirroir.auth.approve.keyboard", endingWith: .inputClosed, reading: readLine, as: { .line($0) })
        let signIns = openSignIns(sharing)
        defer { signIns?.channel.close() }
        if let signIns {
            inbox.fill(named: "mirroir.auth.approve.signins", endingWith: .signIns([]), reading: { () -> [ShownSignIn]? in
                guard case .signIns(let waiting)? = try? signIns.channel.next() else { return nil }
                return waiting
            }, as: { .signIns($0) })
        }
        return ApprovalPrompt.run(ApprovalPrompt.Terminal(
            send: { (try? channel.send($0)) != nil }, next: inbox.take, show: show, discardTyped: discardTyped,
            refuseSignIn: { id in _ = try? signIns?.control.perform(.refuseSignIn(id)) },
            signedIn: {
                guard case .view(let view)? = try? signIns?.control.perform(.list) else { return [] }
                return view.browsers
            }))
    }

    /// The connection that shows who asks to sign in as the owner. Nil when this serve has none.
    private static func openSignIns(_ sharing: ShareSocketClient?) -> (control: ShareSocketClient, channel: ShareSocketClient.Channel)? {
        guard let sharing, let channel = try? sharing.open(.signIns) else { return nil }
        return (sharing, channel)
    }
}
