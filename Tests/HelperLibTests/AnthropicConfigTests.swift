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
// ABOUTME: Tests for the Anthropic diagnosis timeout derived from anthropicMaxTokens.
// ABOUTME: Checks that a 16k reply fits the deadline and the timeout stays within its floor and cap.

import Foundation
import XCTest
@testable import HelperLib

final class AnthropicConfigTests: XCTestCase {

    // MARK: - Timeout

    func testDefaultTimeoutFitsDefaultMaxTokens() {
        // At the SDKs' planning rate a 16000-token reply needs 450 s.
        let timeout = EnvConfig.plannedAnthropicTimeoutSeconds(
            forMaxTokens: TimingConstants.anthropicMaxTokens)
        let needed = Double(TimingConstants.anthropicMaxTokens) * 3600
            / Double(TimingConstants.anthropicPlannedOutputTokensPerHour)
        XCTAssertGreaterThanOrEqual(Double(timeout), needed)
        XCTAssertEqual(timeout, 450)
    }

    func testTimeoutGrowsWithMaxTokensWithinFloorAndCap() {
        let small = EnvConfig.plannedAnthropicTimeoutSeconds(forMaxTokens: TimingConstants.defaultAIMaxTokens)
        XCTAssertEqual(small, TimingConstants.anthropicMinTimeoutSeconds)
        XCTAssertEqual(EnvConfig.plannedAnthropicTimeoutSeconds(forMaxTokens: 19200), 540)
        // A token count that does not divide evenly rounds up, never down.
        XCTAssertEqual(EnvConfig.plannedAnthropicTimeoutSeconds(forMaxTokens: 16001), 451)
    }

    func testTimeoutIsCappedAtTheNonStreamingGuard() {
        // 32000 tokens would plan 900 s; a non-streaming connection is not held that long.
        let large = EnvConfig.plannedAnthropicTimeoutSeconds(forMaxTokens: 32000)
        XCTAssertEqual(large, TimingConstants.anthropicMaxNonStreamingSeconds)
    }
}
