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
// ABOUTME: Keeps a window's ScreenCaptureKit lookup between captures while its ID and frame hold,
// ABOUTME: and captures through it, falling back to a fresh lookup when the kept one fails.

import CoreGraphics
import Foundation

/// How long a kept window lookup stays usable: long enough to cover a settle
/// wait and the reads an action makes right after it.
enum ScreenCaptureKitWindowCacheLifetime {
    static let seconds: TimeInterval = 5
}

/// The last successful ScreenCaptureKit lookup of the captured window, reused
/// by the captures that follow it.
///
/// Reading `SCShareableContent` takes about 200 ms on an Apple-silicon Mac,
/// more than the capture itself (about 125 ms, measured 2026-12-18 on macOS
/// 27.2.1). A settled capture takes at least two frames, so looking the window
/// up again for every frame roughly doubled the wait before every screen read.
///
/// An entry holds only while the window keeps its ID and its frame in points:
/// a rotated or resized mirror needs a capture sized for its new frame, a moved
/// one a display crop at its new place, and a relaunched window has a new ID.
/// It also expires after its lifetime, and any capture that fails drops it
/// (`invalidate`), so the next attempt reads the shareable content afresh.
///
/// Generic over what is kept so the rules can be tested without live
/// ScreenCaptureKit objects; production keeps a `ScreenCaptureKitWindowLookup`.
/// `@unchecked Sendable`: every access to `entry` holds `lock`.
final class ScreenCaptureKitWindowCache<Lookup: Sendable>: @unchecked Sendable {

    private struct Entry {
        let windowID: CGWindowID
        let windowFrame: CGRect
        let lookup: Lookup
        let storedAt: TimeInterval
    }

    private let lock = NSLock()
    private var entry: Entry?
    private let lifetime: TimeInterval
    private let clock: @Sendable () -> TimeInterval

    /// - Parameters:
    ///   - lifetime: how long an entry is reused.
    ///   - clock: seconds on a monotonic clock; a test passes its own.
    init(lifetime: TimeInterval = ScreenCaptureKitWindowCacheLifetime.seconds,
         clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.lifetime = lifetime
        self.clock = clock
    }

    /// The stored lookup for this window, or nil when there is none, it is for
    /// another window or frame, or it has expired.
    func lookup(windowID: CGWindowID, windowFrame: CGRect) -> Lookup? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry, entry.windowID == windowID, entry.windowFrame == windowFrame,
              clock() - entry.storedAt < lifetime else { return nil }
        return entry.lookup
    }

    /// Keep a lookup that found the window. The caller keeps only those, so a
    /// window that appears is seen on the next capture.
    func store(_ lookup: Lookup, windowID: CGWindowID, windowFrame: CGRect) {
        lock.lock()
        defer { lock.unlock() }
        entry = Entry(windowID: windowID, windowFrame: windowFrame, lookup: lookup, storedAt: clock())
    }

    /// Forget the stored lookup.
    func invalidate() {
        lock.lock()
        defer { lock.unlock() }
        entry = nil
    }

    /// Capture the window through the kept lookup when there is one, else
    /// through a fresh one (`lookUp`), which is kept when `isFound` says it
    /// found the window.
    ///
    /// A capture through the kept lookup that gives no image drops it and
    /// starts over from a fresh lookup, so a stale lookup costs one extra
    /// capture, never a failure. A fresh lookup whose capture gives no image
    /// is dropped too. `reply` is called exactly once.
    func capture(
        windowID: CGWindowID, windowFrame: CGRect,
        lookUp: @escaping @Sendable (@escaping @Sendable (Lookup) -> Void) -> Void,
        isFound: @escaping @Sendable (Lookup) -> Bool,
        captureWith: @escaping @Sendable (Lookup, @escaping @Sendable (WindowImageReply) -> Void) -> Void,
        reply: @escaping @Sendable (WindowImageReply) -> Void
    ) {
        let fresh: @Sendable () -> Void = { [self] in
            lookUp { lookup in
                if isFound(lookup) { self.store(lookup, windowID: windowID, windowFrame: windowFrame) }
                captureWith(lookup) { result in
                    if case .image = result {} else { self.invalidate() }
                    reply(result)
                }
            }
        }
        guard let kept = lookup(windowID: windowID, windowFrame: windowFrame) else {
            fresh()
            return
        }
        captureWith(kept) { [self] result in
            if case .image = result {
                reply(result)
                return
            }
            DebugLog.log("ScreenCaptureKitShot", "kept lookup of window \(windowID) gave no image; looking it up again")
            self.invalidate()
            fresh()
        }
    }
}
