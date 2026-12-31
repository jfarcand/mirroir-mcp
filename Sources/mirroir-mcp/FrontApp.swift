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
// ABOUTME: Remembers whether what mirroir sent last left the iPhone in an app or on a screen that opens every app.
// ABOUTME: A read cannot always tell: the Home Screen's search button can be off, or in a language not known.

import Foundation

/// Where the input sent so far left the iPhone. Home, the App Switcher and Spotlight leave the app in
/// front the moment they are sent, before any frame shows it; opening an app by name comes back to one.
final class FrontApp: Sendable {

    enum State: Sendable, Equatable {
        /// An app was opened by name, and nothing sent since left it.
        case app
        /// The Home Screen, the App Switcher or Spotlight was asked for, and nothing was pressed since.
        case left
        /// Not known: nothing was opened by name yet, or something was pressed on such a screen, which may
        /// have opened an app or a folder of apps. The settled screen decides.
        case unknown
    }

    private let lock = NSLock()
    // Guarded by `lock`.
    nonisolated(unsafe) private var current = State.unknown

    var state: State { lock.withLock { current } }

    func leave() { lock.withLock { current = .left } }
    func open() { lock.withLock { current = .app } }
    func press() { lock.withLock { if current == .left { current = .unknown } } }
}
