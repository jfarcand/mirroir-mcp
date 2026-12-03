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
// ABOUTME: Watches the public listener's certificate and key files and hands over a new identity when they change.
// ABOUTME: A change that does not load, or no longer covers the host, is logged and the identity already served is kept.

import Darwin
import Foundation
import HelperLib

/// Polls the certificate and key files of the public listener. When either
/// changes (modification time, inode or size), the pair is loaded and
/// checked again; a servable identity is passed to `onReload`, anything else
/// is logged and the current identity stays. It warns while the certificate
/// served is close to expiry.
final class TLSIdentityWatcher: @unchecked Sendable {
    // @unchecked Sendable: every stored var is guarded by `lock`.

    /// What one look at the files found.
    enum Outcome: Equatable {
        case unchanged
        /// A new identity was loaded and handed to `onReload`.
        case reloaded
        /// The files changed but could not be served; the reason was logged.
        case kept(String)
    }

    /// What `stat` says about a file, enough to see it replaced.
    struct FileStamp: Equatable {
        let device: Int32
        let inode: UInt64
        let size: Int64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int

        /// The stamp of the file `path` resolves to, or nil when there is none.
        static func of(_ path: String) -> FileStamp? {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            return FileStamp(device: info.st_dev, inode: info.st_ino, size: info.st_size,
                             modifiedSeconds: info.st_mtimespec.tv_sec, modifiedNanoseconds: info.st_mtimespec.tv_nsec)
        }
    }

    private let certificatePath: String
    private let keyPath: String
    private let host: String
    private let interval: TimeInterval
    private let now: @Sendable () -> Date
    private let log: @Sendable (String) -> Void
    private let onReload: @Sendable (TLSIdentity) -> Void
    private let queue = DispatchQueue(label: "mirroir.serve.tls-watcher")
    private let lock = NSLock()
    private var stamps: [FileStamp?] = []
    private var served: TLSIdentity?
    private var warnedDaysLeft: Int?
    private var timer: DispatchSourceTimer?

    /// - Parameters:
    ///   - host: The public URL's host, which every identity must cover.
    ///   - interval: Seconds between two looks.
    ///   - onReload: Receives each new servable identity, on the watcher's queue.
    init(certificatePath: String, keyPath: String, host: String,
         interval: TimeInterval = TimeInterval(TimingConstants.tlsReloadPollSeconds),
         now: @escaping @Sendable () -> Date = { Date() },
         log: @escaping @Sendable (String) -> Void = { DebugLog.persist("serve", $0) },
         onReload: @escaping @Sendable (TLSIdentity) -> Void) {
        self.certificatePath = certificatePath
        self.keyPath = keyPath
        self.host = host
        self.interval = interval
        self.now = now
        self.log = log
        self.onReload = onReload
    }

    /// Remember the files as they are now, behind `identity`, and start polling.
    func start(serving identity: TLSIdentity) {
        lock.withLock {
            stamps = currentStamps()
            served = identity
        }
        warnIfExpiringSoon()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in _ = self?.check() }
        lock.withLock { self.timer = timer }
        timer.resume()
    }

    func stop() {
        lock.withLock {
            timer?.cancel()
            timer = nil
        }
    }

    /// One look at the files. `start` runs it on a timer; tests call it directly.
    @discardableResult
    func check() -> Outcome {
        let latest = currentStamps()
        let changed = lock.withLock { () -> Bool in
            guard latest != stamps else { return false }
            stamps = latest
            return true
        }
        guard changed else {
            warnIfExpiringSoon()
            return .unchanged
        }
        do {
            let identity = try TLSListener.loadServable(certificatePath: certificatePath, keyPath: keyPath,
                                                        host: host, now: now())
            lock.withLock {
                served = identity
                warnedDaysLeft = nil
            }
            log("the certificate in \(certificatePath) changed; serving the new one")
            onReload(identity)
            warnIfExpiringSoon()
            return .reloaded
        } catch {
            let reason = error.localizedDescription
            log("the certificate files changed but cannot be served (\(reason)); the current certificate stays")
            return .kept(reason)
        }
    }

    private func currentStamps() -> [FileStamp?] {
        [FileStamp.of(certificatePath), FileStamp.of(keyPath)]
    }

    /// Log once for each whole day left, while the served certificate is
    /// within the warning window.
    private func warnIfExpiringSoon() {
        let message = lock.withLock { () -> String? in
            guard let leaf = served?.leaf, let days = TLSListener.daysLeftIfExpiringSoon(leaf, now: now()),
                  days != warnedDaysLeft else { return nil }
            warnedDaysLeft = days
            return "WARNING: the certificate in \(certificatePath) expires in \(days) day(s); renew it"
        }
        if let message { log(message) }
    }
}
