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
// ABOUTME: Tests SerialJobLoop, the one thread serve and the stdio server answer requests on.
// ABOUTME: What a job autoreleases is released when the job ends, not when the process does.

import Foundation
import os
import XCTest
@testable import mirroir_mcp

final class SerialJobLoopTests: XCTestCase {

    /// Counts its own release.
    private final class Tracked: Sendable {
        let onRelease: @Sendable () -> Void
        init(onRelease: @escaping @Sendable () -> Void) { self.onRelease = onRelease }
        deinit { onRelease() }
    }

    func testWhatAJobAutoreleasesIsReleasedBeforeTheNextJob() {
        let loop = SerialJobLoop()
        let released = OSAllocatedUnfairLock(initialState: false)
        let ended = expectation(description: "the loop ended")
        Thread {
            loop.runUntilClosed()
            ended.fulfill()
        }.start()
        loop.submit {
            _ = Unmanaged.passRetained(Tracked { released.withLock { $0 = true } }).autorelease()
        }
        XCTAssertEqual(loop.perform { released.withLock { $0 } }, true)
        loop.close()
        wait(for: [ended], timeout: 5)
    }
}
