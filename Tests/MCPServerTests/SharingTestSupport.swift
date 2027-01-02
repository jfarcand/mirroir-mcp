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
// ABOUTME: What the tests of sharing have in common: a clock they move, a private directory, and stand-in connections.
// ABOUTME: The stand-in connections replace the viewer's hub, which needs a mirrored window, where only joining and leaving count.

import Foundation
@testable import mirroir_mcp

/// A clock the test moves. Its lock makes it safe to read from any thread.
final class SharingClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { date } }
    func move(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
}

/// A directory for the files of one test.
struct SharingDirectory {
    /// Short, because a socket's path has room for about a hundred bytes.
    let path = "/tmp/mirroir-sharing-" + UUID().uuidString.prefix(13)

    func file(_ name: String) -> String { path + "/" + name }

    func remove() throws {
        guard FileManager.default.fileExists(atPath: path) else { return }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        try FileManager.default.removeItem(atPath: path)
    }

    /// Make every replacement of `name` fail while the file can still be read
    /// and removed: its temporary file's place is taken by a directory that is not empty.
    func setWrites(of name: String, possible: Bool) throws {
        let blocker = "\(file(name)).\(getpid()).tmp"
        if possible {
            try FileManager.default.removeItem(atPath: blocker)
        } else {
            try FileManager.default.createDirectory(atPath: blocker + "/x", withIntermediateDirectories: true)
        }
    }

    func setWritable(_ writable: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: writable ? 0o700 : 0o500], ofItemAtPath: path)
    }
}

/// Stands in for the viewer's hub: one connection per share, which leaves as soon as it is cut.
final class StandInConnections: GuestConnections, @unchecked Sendable {
    private let lock = NSLock()
    private var open: [ShareID: (id: UInt64, watcher: GuestWatcher)] = [:]
    private var nextID: UInt64 = 0
    private var cuts: [ShareID?] = []
    /// A connection that is cut stays, as when its bytes cannot be taken back in time.
    var ignoresCuts = false
    /// Runs at each cut, before the connection goes: what a page that asks at once would be told.
    var onCut: (() -> Void)?

    /// Connect, as the hub does it: refused when the share is over, and in place of the page before it.
    func connect(_ watcher: GuestWatcher) -> Bool {
        guard watcher.mayWatch() else { return false }
        let (id, replaced) = lock.withLock { () -> (UInt64, UInt64?) in
            nextID += 1
            let before = open[watcher.identity.share]?.id
            open[watcher.identity.share] = (nextID, watcher)
            return (nextID, before)
        }
        watcher.joined(id, replaced)
        return true
    }

    func leave(_ share: ShareID) {
        guard let gone = lock.withLock({ open.removeValue(forKey: share) }) else { return }
        gone.watcher.left(gone.id)
    }

    func cutGuests(of share: ShareID?) {
        onCut?()
        let gone = lock.withLock { () -> [ShareID] in
            cuts.append(share)
            return ignoresCuts ? [] : share.map { [$0] } ?? Array(open.keys)
        }
        gone.forEach(leave)
    }

    func isConnected(_ share: ShareID) -> Bool { lock.withLock { open[share] != nil } }
}
