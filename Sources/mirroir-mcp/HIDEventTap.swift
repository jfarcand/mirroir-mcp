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
// ABOUTME: Posts an event to the system-wide HID event tap, the one path that needs macOS's event-posting grant.
// ABOUTME: Counts what it posts, so a reply warns about that grant only when its call used this path.

import CoreGraphics
import os

/// The HID event tap. macOS drops what a process without the event-posting
/// grant sends here, with no error. Events posted to one process or to one
/// window do not pass through it.
enum HIDEventTap {
    private static let posted = OSAllocatedUnfairLock(initialState: 0)

    /// How many events this process has posted here.
    static var count: Int { posted.withLock { $0 } }

    static func post(_ event: CGEvent) {
        posted.withLock { $0 += 1 }
        event.post(tap: .cghidEventTap)
    }
}
