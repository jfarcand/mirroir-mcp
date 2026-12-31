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
// ABOUTME: The relay console's display when the menu bar app draws it: frames go to a handler, clicks come back as actions.
// ABOUTME: RelayConsole keeps its loop and its rules; this stands where the terminal stands for `mirroir-mcp relay`.

import Foundation

/// Hands `RelayConsole`'s frames to the menu bar app, and the person's clicks to `RelayConsole`.
final class MenuBarDisplay: RelayConsoleDisplaying, @unchecked Sendable {
    // @unchecked Sendable: `actions` is guarded by `lock`; the rest is immutable.
    private let lock = NSLock()
    private var actions: [RelayConsoleAction] = []
    private let arrived = DispatchSemaphore(value: 0)
    private let onFrame: @Sendable (RelayConsoleSnapshot) -> Void

    /// - Parameter onFrame: gets every frame, on the console's thread.
    init(onFrame: @escaping @Sendable (RelayConsoleSnapshot) -> Void) {
        self.onFrame = onFrame
    }

    /// Queue what the person clicked, from any thread.
    func send(_ action: RelayConsoleAction) {
        lock.withLock { actions.append(action) }
        arrived.signal()
    }

    func open() throws {}

    func draw(_ stateJSON: String) throws {
        onFrame(try JSONDecoder().decode(RelayConsoleSnapshot.self, from: Data(stateJSON.utf8)))
    }

    func nextAction(timeout: TimeInterval) -> RelayConsoleAction {
        guard arrived.wait(timeout: .now() + timeout) == .success else { return .none }
        return lock.withLock { actions.isEmpty ? .none : actions.removeFirst() }
    }

    func close() {}

    func restore() {}
}
