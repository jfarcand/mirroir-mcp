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
// ABOUTME: One sharing request kept open on a thread of its own: the list as it changes, or the codes of one screen.
// ABOUTME: A watch is opened again when it closes; without serve it reads the files. Codes live only while theirs is open.

import Foundation

/// Lifecycle: `start` once, then `current` from any thread, then `stop` for good. Closing it is what
/// makes the codes it showed stop working.
final class SharingFeed: @unchecked Sendable {
    // @unchecked Sendable: every `var` is guarded by `lock`.

    private let directory: String
    private let request: ShareRequest
    /// Seconds between two tries of a watch; nil for a request that is not opened again.
    private let retryDelay: TimeInterval?
    /// Called on any thread after `current` changed.
    private let changed: (@Sendable () -> Void)?
    private let lock = NSLock()
    private let wake = DispatchSemaphore(value: 0)
    private var reply: ShareReply?
    private var isOver = false
    /// How many views were given to `take`.
    private var taken = 0
    private var channel: ShareSocketClient.Channel?
    private var isStarted = false
    private var isStopped = false

    init(directory: String, request: ShareRequest, retryDelay: TimeInterval? = nil,
         changed: (@Sendable () -> Void)? = nil) {
        self.directory = directory
        self.request = request
        self.retryDelay = retryDelay
        self.changed = changed
    }

    /// The last reply, and whether no other will come.
    var current: (reply: ShareReply?, isOver: Bool) { lock.withLock { (reply, isOver) } }

    /// A second call does nothing.
    func start() {
        let isFirst: Bool = lock.withLock {
            guard !isStarted, !isStopped else { return false }
            isStarted = true
            return true
        }
        guard isFirst else { return }
        let thread = Thread { [self] in run() }
        thread.name = "mirroir.sharing.feed"
        thread.start()
    }

    func stop() {
        let open: ShareSocketClient.Channel? = lock.withLock {
            isStopped = true
            return channel
        }
        open?.close()
        wake.signal()
    }

    private func run() {
        while true {
            // This thread has no run loop: without a pool, what each try leaves would stay until the app quits.
            let isBusy = autoreleasepool { follow() }
            guard let retryDelay, !lock.withLock({ isStopped }) else { break }
            if !isBusy { autoreleasepool { readList() } }
            _ = wake.wait(timeout: .now() + retryDelay)
            if lock.withLock({ isStopped }) { break }
        }
        lock.withLock { isOver = true }
        changed?()
    }

    /// Use `view`, read after something was changed here, until serve or the files say more.
    /// A connection that is open gives its own.
    func take(_ view: SharingView) {
        lock.withLock {
            guard channel == nil else { return }
            taken += 1
            reply = .view(view)
        }
        changed?()
    }

    private func readList() {
        let before = lock.withLock { taken }
        let listed: ShareReply
        do {
            listed = try ShareOwnerControl(directory: directory).perform(.list)
        } catch {
            listed = .refused(error.localizedDescription)
        }
        lock.withLock { if taken == before { reply = listed } }
        changed?()
    }

    /// Keep each reply of one connection until it closes.
    ///
    /// - Returns: whether serve has no place for it.
    private func follow() -> Bool {
        guard let opened = try? ShareSocketClient(directory: directory).open(request) else { return false }
        defer { opened.close() }
        let isKept: Bool = lock.withLock {
            guard !isStopped else { return false }
            channel = opened
            return true
        }
        guard isKept else { return false }
        var isBusy = false
        while let next = autoreleasepool(invoking: { try? opened.next() }) {
            isBusy = next == .busy
            lock.withLock { reply = next }
            changed?()
        }
        lock.withLock { channel = nil }
        return isBusy
    }
}
