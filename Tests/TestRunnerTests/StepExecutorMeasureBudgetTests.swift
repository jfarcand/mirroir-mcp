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
// ABOUTME: Tests that a measure step whose max is no length of time fails before its action runs.
// ABOUTME: Extends StepExecutorTests, whose stubs stand in for the phone; a skill file can carry such a max.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

extension StepExecutorTests {

    private func measureStep(maxSeconds: Double) -> SkillStep {
        .measure(name: "login_time", action: .tap(label: "Login"), until: "Dashboard", maxSeconds: maxSeconds)
    }

    private func showLogin() {
        describer.describeResult = ScreenDescriber.DescribeResult(
            elements: [TapPoint(text: "Login", tapX: 200, tapY: 400, confidence: 0.95)],
            screenshotBase64: "")
    }

    func testMeasureWithANegativeMaxFailsBeforeItsAction() {
        showLogin()
        let result = executor.execute(step: measureStep(maxSeconds: -1), stepIndex: 0, skillName: "test")
        XCTAssertEqual(result.status, .failed)
        XCTAssertTrue(result.message?.contains("max_seconds") ?? false, result.message ?? "")
        XCTAssertTrue(input.tapCalls.isEmpty, "the action did not run")
    }

    /// `max: nan` in a skill file parses as a number.
    func testMeasureWithAMaxThatIsNoNumberFailsBeforeItsAction() {
        showLogin()
        for max in [Double.nan, .infinity, 1e19] {
            let result = executor.execute(step: measureStep(maxSeconds: max), stepIndex: 0, skillName: "test")
            XCTAssertEqual(result.status, .failed, "\(max)")
            XCTAssertTrue(input.tapCalls.isEmpty, "the action did not run for \(max)")
        }
    }
}
