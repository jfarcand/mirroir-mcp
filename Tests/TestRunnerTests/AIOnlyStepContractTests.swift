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
// ABOUTME: Pins the AI-only step seam between mirroir-mcp and mirroir-run to shared fixtures in crates/mirroir-run/.
// ABOUTME: The AI-only kinds list, and the byte-exact report a skill with a not-evaluated step produces.

import XCTest
@testable import mirroir_mcp

/// mirroir-run refuses an AI-only step inside an `ios` block and reads the
/// report `mirroir-mcp test` writes. Both depend on what Swift calls AI-only
/// and how it reports one, so each is pinned to a file the Rust tests read too.
final class AIOnlyStepContractTests: XCTestCase {

    /// `SkillParser.aiOnlyStepTypes` is exactly the list the runner's
    /// `AI_ONLY_STEP_KINDS` is pinned to (crates/mirroir-run/src/parser/surface.rs).
    func testAIOnlyStepTypesMatchTheRunnerFixture() throws {
        let data = try Data(contentsOf: runnerFixture("ai-only-step-kinds.json"))
        let kinds = try JSONDecoder().decode([String].self, from: data)
        XCTAssertEqual(kinds, kinds.sorted(), "fixture must stay sorted")
        XCTAssertEqual(Set(kinds), SkillParser.aiOnlyStepTypes)
        XCTAssertEqual(kinds.count, SkillParser.aiOnlyStepTypes.count)
    }

    /// A skill whose device steps pass but which holds an AI-only step reports
    /// failed, carrying the not-evaluated reason. The runner's report ingest
    /// test reads this same file and must count it as a failure.
    func testNotEvaluatedReportMatchesTheRunnerFixture() throws {
        let verify = SkillStep.skipped(
            stepType: "verify", reason: "AI-only step — requires human interpretation")
        let result = ConsoleReporter.SkillResult(
            name: "check-alarms", filePath: "check-alarms.yaml",
            stepResults: [
                StepResult(step: .launch(appName: "Clock"), status: .passed,
                           message: nil, durationSeconds: 0.5),
                .notEvaluated(verify, stepType: "verify"),
                StepResult(step: .tap(label: "Alarmes"), status: .passed,
                           message: nil, durationSeconds: 0.5),
            ],
            durationSeconds: 1)
        XCTAssertFalse(result.passed)
        let data = try PlaywrightReportWriter.document(
            results: [result], screenCaptures: [0: "Alarmes Aucune alarme\n"], captureKey: "ios")
        let actual = String(decoding: data, as: UTF8.self)
        let expected = try String(
            contentsOf: runnerFixture("mirroir-mcp-report-not-evaluated.json"), encoding: .utf8)
        XCTAssertEqual(actual, expected, "writer output drifted from the runner fixture:\n\(actual)")
    }

    // MARK: - Helpers

    private func runnerFixture(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("crates/mirroir-run/src/target/fixtures")
            .appendingPathComponent(name)
    }
}
