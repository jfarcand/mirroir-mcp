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
// ABOUTME: Puts what several threads read, the keyboard and a socket, in one line for a prompt that waits for either.
// ABOUTME: Events come out in the order they went in.

import Foundation

final class TerminalInbox<Event: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let ready = DispatchSemaphore(value: 0)
    private var events: [Event] = []

    func put(_ event: Event) {
        lock.withLock { events.append(event) }
        ready.signal()
    }

    func take() -> Event {
        ready.wait()
        return lock.withLock { events.removeFirst() }
    }

    /// Put what `read` gives, turned by `event`, until it gives nil; then put `end`.
    func fill<Value>(named name: String, endingWith end: Event, reading read: @escaping @Sendable () -> Value?,
                     as event: @escaping @Sendable (Value) -> Event) {
        let thread = Thread { [self] in
            while let value = read() { put(event(value)) }
            put(end)
        }
        thread.name = name
        thread.start()
    }
}
