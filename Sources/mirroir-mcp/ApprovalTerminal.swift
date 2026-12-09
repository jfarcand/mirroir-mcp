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

    /// Events from the two readers, in the order they happened.
    private final class Inbox: @unchecked Sendable {
        private let lock = NSLock()
        private let ready = DispatchSemaphore(value: 0)
        private var events: [ApprovalPrompt.Event] = []

        func put(_ event: ApprovalPrompt.Event) {
            lock.withLock { events.append(event) }
            ready.signal()
        }

        func take() -> ApprovalPrompt.Event {
            ready.wait()
            return lock.withLock { events.removeFirst() }
        }
    }

    /// Wait on the serve that `opener` reaches, with the keyboard `readLine`
    /// reads and the terminal `show` writes to.
    ///
    /// - Returns: The command's exit code.
    static func run(opener: any ApprovalChannelOpening,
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
        let inbox = Inbox()
        let replies = Thread {
            while true {
                guard let reply = try? channel.receive() else {
                    inbox.put(.channelClosed)
                    return
                }
                inbox.put(.reply(reply))
            }
        }
        replies.name = "mirroir.auth.approve.replies"
        replies.start()
        let keyboard = Thread {
            while let line = readLine() { inbox.put(.line(line)) }
            inbox.put(.inputClosed)
        }
        keyboard.name = "mirroir.auth.approve.keyboard"
        keyboard.start()
        return ApprovalPrompt.run(ApprovalPrompt.Terminal(
            send: { (try? channel.send($0)) != nil }, next: inbox.take, show: show, discardTyped: discardTyped))
    }
}
