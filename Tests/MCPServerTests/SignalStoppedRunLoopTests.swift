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
// ABOUTME: Tests that SignalStoppedRunLoop returns when its signal arrives, and the process survives the signal.
// ABOUTME: SIGUSR2 stands in for record's Ctrl+C, so the test runner's own SIGINT handling is untouched.

import XCTest
@testable import mirroir_mcp

final class SignalStoppedRunLoopTests: XCTestCase {

    func testTheSignalStopsTheLoopAndTheProcessLivesOn() {
        let finished = DispatchSemaphore(value: 0)
        let thread = Thread {
            // A run loop with no source returns at once; a timer keeps it running.
            let keepAlive = Timer(timeInterval: 60, repeats: true) { _ in }
            RunLoop.current.add(keepAlive, forMode: .default)
            SignalStoppedRunLoop.run(stoppedBy: SIGUSR2)
            keepAlive.invalidate()
            finished.signal()
        }
        thread.start()
        // Give the thread time to install its source before the signal is sent.
        Thread.sleep(forTimeInterval: 0.3)
        kill(getpid(), SIGUSR2)
        XCTAssertEqual(finished.wait(timeout: .now() + 5), .success, "the loop returns when the signal arrives")
    }
}
