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
// ABOUTME: Keeps the one approval wait open while the relay terminal app runs: when a wait ends, the next one starts.
// ABOUTME: Holds the waiting requests serve sends, and refuses one by its code; it never approves anything.

import Foundation
import HelperLib

/// The relay terminal app's end of the approval socket. One thread holds a connection that
/// sent `.wait`; when serve ends it (time limit, an approval, a refusal of all), the thread
/// opens the next. Busy or no serve: it waits `retryDelay` and tries again.
final class RelayConsoleListener: @unchecked Sendable {
    // @unchecked Sendable: `state`, `channel`, `started` and `stopped` are guarded by `lock`.

    /// What the panel shows of the wait.
    struct State: Equatable, Sendable {
        var listening: RelayConsoleSnapshot.Listening
        var pending: [ApprovalSummary]
    }

    private let opener: any ApprovalChannelOpening
    private let retryDelay: TimeInterval
    private let lock = NSLock()
    private let wake = DispatchSemaphore(value: 0)
    private var state = State(listening: .noServe, pending: [])
    private var channel: (any ApprovalChannel)?
    private var started = false
    private var stopped = false

    init(opener: any ApprovalChannelOpening, retryDelay: TimeInterval) {
        self.opener = opener
        self.retryDelay = retryDelay
    }

    /// The wait as it stands.
    var current: State { lock.withLock { state } }

    /// Start listening; a second call does nothing.
    func start() {
        let first: Bool = lock.withLock {
            guard !started, !stopped else { return false }
            started = true
            return true
        }
        guard first else { return }
        let thread = Thread { [self] in loop() }
        thread.name = "mirroir.relay.console.approvals"
        thread.start()
    }

    /// Stop listening for good: the connection closes, which ends the wait at serve.
    func stop() {
        let open: (any ApprovalChannel)? = lock.withLock {
            stopped = true
            return channel
        }
        open?.close()
        wake.signal()
    }

    /// Refuse the waiting request that shows `code`; the wait goes on. False when no wait is
    /// open to send it on.
    func refuse(code: String) -> Bool {
        guard let open = lock.withLock({ channel }) else { return false }
        return (try? open.send(.refuse(code: code))) != nil
    }

    /// Set what the app of the waiting request that shows `code` may do once approved. False as for `refuse`.
    func choose(_ rules: CallerRules, code: String) -> Bool {
        guard let open = lock.withLock({ channel }) else { return false }
        return (try? open.send(.choose(code: code, rules: rules))) != nil
    }

    private var isStopped: Bool { lock.withLock { stopped } }

    private func loop() {
        while !isStopped {
            let opened: any ApprovalChannel
            do {
                opened = try opener.open()
            } catch {
                update { $0 = State(listening: .noServe, pending: []) }
                pause()
                continue
            }
            let kept: Bool = lock.withLock {
                guard !stopped else { return false }
                channel = opened
                return true
            }
            guard kept else {
                opened.close()
                return
            }
            let outcome = hold(opened)
            opened.close()
            lock.withLock { channel = nil }
            update { $0.pending = [] }
            // A connection that never began a wait, or a wait someone else holds, is tried again later.
            if outcome != .ended { pause() }
        }
    }

    /// How a connection ended.
    private enum Outcome {
        /// The wait began and serve ended it: the next starts at once.
        case ended
        /// Another `auth approve` holds the wait.
        case busy
        /// The connection closed before any wait began.
        case refused
    }

    /// Send `.wait` on `opened` and follow its replies until serve ends the wait.
    private func hold(_ opened: any ApprovalChannel) -> Outcome {
        guard (try? opened.send(.wait)) != nil else { return .refused }
        var began = false
        while let reply = try? opened.receive() {
            switch reply {
            case .waiting:
                began = true
                update { $0.listening = .on }
            case .busy:
                update { $0 = State(listening: .busy, pending: []) }
                return .busy
            case .pending(let list):
                update { $0.pending = list }
            case .approved, .refused, .phone:
                break
            case .timeLimit:
                return .ended
            }
        }
        return began ? .ended : .refused
    }

    private func update(_ change: (inout State) -> Void) {
        lock.withLock { change(&state) }
    }

    private func pause() {
        _ = wake.wait(timeout: .now() + retryDelay)
    }
}
