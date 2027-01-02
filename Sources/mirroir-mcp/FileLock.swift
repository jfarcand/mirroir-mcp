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
// ABOUTME: An exclusive flock on a lock file, held across a read-modify-write of a file other mirroir processes share.
// ABOUTME: Used by the OAuth state, agent notes and keyboard-layout answers, which a CLI and a server may write at once.

import Foundation

/// Serializes read-modify-write sequences across processes. An `NSLock`
/// orders the threads of one process only; two mirroir processes (a server
/// and the CLI, or two servers) saving at once would each write what they
/// read and lose the other's change.
enum FileLock {

    /// The lock file could not be opened or locked.
    struct Unavailable: Error, Equatable {
        let path: String
    }

    /// Run `body` holding the exclusive lock of the file at `path`, created
    /// (mode 0600) when missing. Blocks while another process holds it.
    ///
    /// - Throws: `Unavailable` when the lock cannot be taken, or whatever
    ///   `body` throws.
    static func withExclusiveLock<Result>(at path: String, _ body: () throws -> Result) throws -> Result {
        let descriptor = open(path, O_CREAT | O_RDWR | O_NOFOLLOW, PrivateFile.fileMode)
        guard descriptor >= 0 else { throw Unavailable(path: path) }
        defer { close(descriptor) }
        var taken = flock(descriptor, LOCK_EX)
        // A signal that arrives during the wait is not a reason to give up.
        while taken != 0, errno == EINTR { taken = flock(descriptor, LOCK_EX) }
        guard taken == 0 else { throw Unavailable(path: path) }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }
}
