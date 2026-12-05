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
// ABOUTME: Runs the current run loop until a signal arrives, handled on a dispatch queue rather than in a handler.
// ABOUTME: Used by `record`, which runs an event tap until Ctrl+C and then saves what it recorded.

import Foundation

/// Runs the calling thread's run loop until a signal stops it. The signal is
/// delivered through a dispatch source, because `CFRunLoopStop` is not safe
/// to call from a signal handler, and its default action is ignored while
/// the loop runs, so the process lives on to act after it stops.
enum SignalStoppedRunLoop {

    /// Run the current run loop until `signalNumber` arrives, then restore the
    /// signal's default action.
    static func run(stoppedBy signalNumber: Int32) {
        nonisolated(unsafe) let runLoop = CFRunLoopGetCurrent()
        signal(signalNumber, SIG_IGN)
        let source = DispatchSource.makeSignalSource(
            signal: signalNumber, queue: DispatchQueue(label: "mirroir.signal-stopped-run-loop"))
        source.setEventHandler { CFRunLoopStop(runLoop) }
        source.resume()
        CFRunLoopRun()
        source.cancel()
        signal(signalNumber, SIG_DFL)
    }
}
