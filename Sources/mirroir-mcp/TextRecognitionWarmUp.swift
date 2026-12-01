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
// ABOUTME: Tracks the startup OCR warm-up, so serve's agent calls wait for it before taking the serial loop.
// ABOUTME: A call held there leaves the loop to viewer input, and status reports the warm-up while it runs.

import Foundation

/// The OCR warm-up a server starts with.
///
/// On macOS 27 the first read by a new build compiles Vision's text model,
/// which took up to three minutes on a slower Mac. A screen read that arrives
/// during the compile waits for it, and on `serve` it would wait while holding
/// the serial loop every other call needs, viewer input included. Waiting here
/// first, off the loop, keeps the loop free until the read can actually run.
final class TextRecognitionWarmUp: @unchecked Sendable {
    /// The warm-up of this process.
    static let shared = TextRecognitionWarmUp()

    /// The longest a call waits for the warm-up. A warm-up still running after
    /// this is taken as stuck, and the call goes ahead and pays for it itself.
    static let maximumWait: TimeInterval = 300

    /// How often a waiting call checks whether its client has left.
    static let cancelCheckInterval: TimeInterval = 1

    /// Tools that never read the screen through OCR and so need not wait.
    /// `status` is the one a person asks when the server seems stuck. Over
    /// `serve`, HTTP requests are answered in arrival order, so a `status`
    /// sent after a waiting screen read is answered after it.
    static let toolsThatSkipTheWait: Set<String> = ["status"]

    private let condition = NSCondition()
    private var startedAt: Date?

    /// Mark the warm-up as running.
    func begin(at now: Date = Date()) {
        condition.lock()
        startedAt = now
        condition.unlock()
    }

    /// Mark the warm-up as done and release every call waiting for it.
    func finish() {
        condition.lock()
        startedAt = nil
        condition.broadcast()
        condition.unlock()
    }

    /// How long the warm-up has run, or nil when none is running.
    func runningFor(at now: Date = Date()) -> TimeInterval? {
        condition.lock()
        defer { condition.unlock() }
        return startedAt.map { now.timeIntervalSince($0) }
    }

    /// Block until the warm-up is done, `timeout` passes, or `isCancelled`
    /// turns true. Returns true when no warm-up is running any more.
    @discardableResult
    func waitUntilFinished(timeout: TimeInterval = maximumWait,
                           checkEvery interval: TimeInterval = cancelCheckInterval,
                           isCancelled: () -> Bool = { false }) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        condition.lock()
        defer { condition.unlock() }
        while startedAt != nil {
            let now = Date()
            if now >= deadline || isCancelled() { return false }
            condition.wait(until: min(deadline, now.addingTimeInterval(interval)))
        }
        return true
    }

    /// Whether a JSON-RPC call has to wait for the warm-up before it runs.
    static func callWaits(method: String, toolName: String?) -> Bool {
        guard method == "tools/call" else { return false }
        return !toolsThatSkipTheWait.contains(toolName ?? "")
    }

    /// The line `status` adds while the warm-up runs.
    func statusLine(at now: Date = Date()) -> String? {
        runningFor(at: now).map {
            "OCR warm-up running for \(Int($0)) s: on macOS 27 the first read of a new build compiles "
                + "Vision's text model. Screen reads wait for it; viewer input does not."
        }
    }
}
