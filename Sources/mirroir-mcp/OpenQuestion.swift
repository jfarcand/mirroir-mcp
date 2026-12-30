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
// ABOUTME: Marks, for every mirroir process on this Mac, that a question to the owner is on screen.
// ABOUTME: No input is sent meanwhile: a click or a key sent for the phone could land on the dialog and answer it.

import Darwin
import Foundation
import HelperLib

/// A question to the owner that is open right now. It holds an exclusive lock
/// on a file, which the system drops when its process ends however it ends, so
/// a crash never leaves input held. The lock also keeps it to one question at
/// a time on the Mac.
final class OpenQuestion {

    /// The lock file's name in the global config directory.
    static let fileName = "asking.lock"

    static var path: String { PermissionPolicy.globalConfigDir + "/" + fileName }

    /// Tries at the lock, and the wait between them: `isOpen` in another
    /// process holds it for an instant.
    private static let attempts = 5
    private static let retryMicroseconds: useconds_t = 20_000

    private let descriptor: Int32

    private init(descriptor: Int32) { self.descriptor = descriptor }

    deinit { close(descriptor) }

    /// Open a question, or nil when another is open or the file cannot be
    /// locked. It stays open while the returned value lives.
    static func open(at path: String = path) -> OpenQuestion? {
        try? FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let descriptor = Darwin.open(path, O_RDWR | O_CREAT | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { return nil }
        for attempt in 1 ... attempts {
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return OpenQuestion(descriptor: descriptor) }
            if attempt < attempts { usleep(retryMicroseconds) }
        }
        close(descriptor)
        return nil
    }

    /// Whether any process on this Mac has a question open.
    static func isOpen(at path: String = path) -> Bool {
        let descriptor = Darwin.open(path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        return flock(descriptor, LOCK_SH | LOCK_NB) != 0 && errno == EWOULDBLOCK
    }
}
