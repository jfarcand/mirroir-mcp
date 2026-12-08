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
// ABOUTME: Runs this process's Vision requests (text, YOLO, saliency) one at a time, waiting for each at most a bound.
// ABOUTME: A read past the bound keeps running so Vision can save its compiled model (GitHub #103).

import Foundation

/// Lets one in-process Vision read run at a time and bounds how long a caller
/// waits for it.
///
/// A read can park for minutes: Vision compiles its text model on a process's
/// first accurate read (45-56 s on macOS 27.2.1), and a stuck compiler service
/// never answers (GitHub #103). Every other read in the same process waits
/// behind a parked one, whatever its level, and so does a CoreML request
/// (the YOLO icon detector waited 20 s behind one), while a read in another
/// process answers (measured 2026-12-07). So a text read that waited past the
/// bound, or found a request already running, reads in a fresh process
/// instead, and an icon pass is skipped for that frame.
///
/// The parked read is never cancelled: left to finish, it saves the compiled
/// model and the next reads in this process are fast again; a process killed
/// mid-compile loses that work (measured).
final class VisionReadGate: @unchecked Sendable {

    /// The gate every in-process Vision read of this process goes through.
    static let shared = VisionReadGate()

    /// What became of one request.
    enum Outcome<Value> {
        /// The request ran and finished within the bound.
        case finished(Result<Value, Error>)
        /// The read ran past the bound; it goes on in the background.
        case timedOut(seconds: TimeInterval)
        /// An earlier read was still running, so this one did not start.
        case busy(runningFor: TimeInterval)
    }

    private let lock = NSCondition()
    private var runningSince: Date?

    /// Run `work` on its own thread and wait for it at most `seconds`; return
    /// `.busy` without running it when an earlier read is still running.
    func run<Value>(waitingAtMost seconds: TimeInterval,
                    _ work: @escaping @Sendable () throws -> Value) -> Outcome<Value> {
        let started = Date()
        let alreadyRunning: Date? = lock.withLock {
            if let since = runningSince { return since }
            runningSince = started
            return nil
        }
        if let since = alreadyRunning {
            return .busy(runningFor: started.timeIntervalSince(since))
        }

        let answer = ReadAnswer<Value>()
        let finished = DispatchSemaphore(value: 0)
        let reader = Thread { [self] in
            let result = Result { try work() }
            answer.set(result)
            lock.withLock {
                runningSince = nil
                lock.broadcast()
            }
            if answer.wasAbandoned {
                DebugLog.persist("OCR", "a read the caller stopped waiting for finished after "
                    + "\(Int(Date().timeIntervalSince(started))) s; reads run in this process again")
            }
            finished.signal()
        }
        reader.name = "mirroir-mcp Vision read"
        reader.qualityOfService = .userInitiated
        reader.start()

        guard finished.wait(timeout: .now() + seconds) == .success, let result = answer.result else {
            answer.abandon()
            return .timedOut(seconds: seconds)
        }
        return .finished(result)
    }

    /// Wait until no request runs, at most `seconds`; true when none does.
    /// A process about to exit waits here for a read it stopped waiting for,
    /// so the model that read is compiling is saved rather than lost.
    func waitUntilIdle(atMost seconds: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        return lock.withLock {
            while runningSince != nil {
                guard lock.wait(until: deadline) else { return runningSince == nil }
            }
            return true
        }
    }

    /// Whether a request is running now.
    var isBusy: Bool { lock.withLock { runningSince != nil } }
}

/// The result one reader thread hands its caller, and whether the caller
/// stopped waiting for it.
private final class ReadAnswer<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Result<Value, Error>?
    private var abandoned = false

    var result: Result<Value, Error>? { lock.withLock { stored } }
    var wasAbandoned: Bool { lock.withLock { abandoned } }

    func set(_ result: Result<Value, Error>) { lock.withLock { stored = result } }
    func abandon() { lock.withLock { abandoned = true } }
}
