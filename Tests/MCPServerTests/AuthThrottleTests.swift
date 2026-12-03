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
// ABOUTME: Tests the wrong-password brake's pending slot: a failure with no refusal delay frees its slot at once.
// ABOUTME: Guards the race where the next attempt saw "another connection is authenticating" instead of its verdict.

import XCTest
@testable import mirroir_mcp

final class AuthThrottleTests: XCTestCase {

    func testAFailureWithNoDelayFreesItsSlotBeforeEndReturns() {
        let throttle = AuthThrottle(baseDelay: 0, maxDelay: 0, maxPending: 1, now: { 1_000 })
        XCTAssertEqual(throttle.begin(), .admitted)
        XCTAssertEqual(throttle.end(.failed), 0)
        XCTAssertEqual(throttle.pendingCount, 0, "nothing to wait out, so the slot is free at once")
        XCTAssertEqual(throttle.begin(), .admitted, "the next attempt is judged, not turned away as concurrent")
    }

    func testAFailureWithADelayKeepsItsSlotUntilTheDelayEnds() {
        let throttle = AuthThrottle(baseDelay: 0.2, maxDelay: 0.2, maxPending: 1, now: { 1_000 })
        XCTAssertEqual(throttle.begin(), .admitted)
        XCTAssertEqual(throttle.end(.failed), 0.2)
        XCTAssertEqual(throttle.pendingCount, 1, "a parallel guess may not run while the refusal waits")
        let released = expectation(description: "slot released after the delay")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
            if throttle.pendingCount == 0 { released.fulfill() }
        }
        wait(for: [released], timeout: 2)
    }
}
