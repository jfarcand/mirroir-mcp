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
// ABOUTME: Tests SkillStepKind: every kind parses from its type key, and the hint and prose tables follow it.
// ABOUTME: record_step and `mirroir compile` must give a step kind the same compiled hint.

import XCTest
@testable import mirroir_mcp

final class SkillStepKindTests: XCTestCase {

    /// A value each kind parses from, so the parser yields that kind.
    private func sampleValue(_ kind: SkillStepKind) -> String {
        switch kind {
        case .measure: return "{ tap: \"Login\", until: \"Home\" }"
        case .drag: return "{ from: \"A\", to: \"B\" }"
        case .switchTarget: return "{ kind: ios, app: \"Notes\" }"
        case .scene: return "{ skill: \"play\", max_frames: 6, max_tokens: 9, max_seconds: 9 }"
        case .condition: return "visible \"Allow\" -> tap: Allow"
        case .repeatUntil: return "until visible \"Done\", max 3 -> swipe: up"
        case .expectChange: return "tap: Next"
        case .launch, .tap, .type, .clearField, .pressKey, .swipe, .waitFor, .assertVisible,
             .assertNotVisible, .screenshot, .home, .openURL, .shake, .scrollTo, .resetApp,
             .setNetwork, .longPress:
            return "General"
        }
    }

    func testEveryKindParsesFromItsTypeKeyAndNamesItBack() {
        for kind in SkillStepKind.allCases {
            let step = SkillParser.parseStep(key: kind.rawValue, rawValue: sampleValue(kind))
            XCTAssertEqual(step.kind, kind, "\(kind.rawValue): \(step.displayName)")
            XCTAssertEqual(step.typeKey, kind.rawValue)
        }
    }

    func testAliasesAndAIOnlyTypes() {
        XCTAssertEqual(SkillStepKind(typeKey: "press_home"), .home)
        XCTAssertEqual(SkillStepKind(typeKey: "switch_target"), .switchTarget)
        XCTAssertNil(SkillStepKind(typeKey: "remember"))
        XCTAssertNil(SkillParser.parseStep(key: "remember", rawValue: "x").kind)
        XCTAssertEqual(SkillParser.parseStep(key: "remember", rawValue: "x").typeKey, "remember")
        XCTAssertEqual(SkillStepKind.clearField.rawValue, SkillParser.clearFieldKey)
        XCTAssertEqual(SkillStepKind.expectChange.rawValue, ControlFlowSteps.expectChangeKey)
    }

    /// record_step hints a one-line condition, repeat or expect_change as live
    /// replay, as `mirroir compile` does; free text stays AI-only.
    func testRecordStepHintsControlFlowAsCompileDoes() {
        func hint(_ type: String, _ label: String?) -> CompiledAction? {
            RecordedStepRules.deriveHints(type: type, label: label, tapX: nil, tapY: nil, matchStrategy: nil,
                                   elapsedMs: nil, scrollCount: nil, scrollDirection: nil)?.compiledAction
        }
        XCTAssertEqual(hint("condition", "visible \"Allow\" -> tap: Allow"), .passthrough)
        XCTAssertEqual(hint("repeat", "until visible \"Done\", max 3 -> swipe: up"), .passthrough)
        XCTAssertEqual(hint("expect_change", "tap: Next"), .passthrough)
        XCTAssertNil(hint("condition", "if the dialog shows, dismiss it"))
        XCTAssertNil(hint("scene", "{ skill: \"play\", max_steps: 3 }"))
        XCTAssertNil(hint("remember", "the code"))
    }

    func testProseNamesEveryKindOrKeepsItAsWritten() {
        XCTAssertEqual(StepProseFormatter.formatSimpleStep(key: "press_home", value: ""), "Press Home")
        XCTAssertEqual(StepProseFormatter.formatSimpleStep(key: "drag", value: "x"), "drag: \"x\"")
        XCTAssertEqual(StepProseFormatter.formatSimpleStep(key: "remember", value: "the code"),
                       "Remember: the code")
        XCTAssertEqual(StepProseFormatter.formatSimpleStep(key: "press_back", value: ""), "press_back")
    }
}
