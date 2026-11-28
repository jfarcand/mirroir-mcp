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
// ABOUTME: Tests for InputGrantCheck: the event-posting grant check and its check_health line.
// ABOUTME: The preflight is injected, so both outcomes run without changing the Mac's grants.

import XCTest
@testable import mirroir_mcp

final class InputGrantCheckTests: XCTestCase {

    func testGrantedPasses() {
        let check = InputGrantCheck.run(grantee: nil, preflight: { true })
        XCTAssertEqual(check.status, .passed)
        XCTAssertEqual(check.name, InputGrantCheck.name)
        XCTAssertNil(check.fixHint)
        XCTAssertEqual(InputGrantCheck.healthLine(check), "[ok] Event posting: permitted")
    }

    func testMissingGrantFailsAndPointsAtAccessibility() {
        let check = InputGrantCheck.run(grantee: .app(name: "Terminal"), preflight: { false })
        XCTAssertEqual(check.status, .failed)
        XCTAssertEqual(check.fixURL, PermissionGuidance.Pane.accessibility.url)
        let line = InputGrantCheck.healthLine(check)
        XCTAssertTrue(line.hasPrefix("[FAIL] Event posting: not permitted"), line)
        XCTAssertTrue(line.contains("\"Terminal\""), line)
        XCTAssertTrue(line.contains("Accessibility"), line)
    }

    func testMissingGrantIsFixedByTheDoctorFixFlow() {
        let check = InputGrantCheck.run(grantee: nil, preflight: { false })
        XCTAssertEqual(DoctorGrantFix.missingPanes(in: [check]), [.accessibility])
    }

    func testWarnedLineIsMarked() {
        let check = DoctorCheck(name: "X", status: .warned, detail: "d", fixHint: "fix it")
        XCTAssertEqual(InputGrantCheck.healthLine(check), "[WARN] X: d — fix it")
    }
}
