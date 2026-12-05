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
// ABOUTME: Tests the writers of a SKILL.md's `## Replay` block: `mirroir migrate` and generate_skill.
// ABOUTME: Each written block must read back as the steps it was written from.

import XCTest
@testable import HelperLib
@testable import mirroir_mcp

/// The steps of `content`'s `## Replay` block; nil when it is absent or malformed.
private func blockSteps(_ content: String) -> [SkillStep]? {
    guard case .yaml(let yaml) = SkillMdReplay.block(in: content) else { return nil }
    return SkillParser.parseSteps(from: yaml)
}

final class SkillMdReplayWriterTests: XCTestCase {

    private func lines(_ steps: [SkillStep]?) -> [String]? {
        steps?.map { $0.nestedText ?? $0.displayName }
    }

    func testMigratedReplayBlockReadsBackAsTheYamlSteps() {
        let yaml = """
        name: Nested
        app: Mail
        description: Nested conditions

        steps:
          # open the inbox first
          - launch: "Mail"
          - type: "${MAIL_USER}"
          - condition:
              if_visible: "Unread"
              then:
                - tap: "Unread"
              else:
                - screenshot: "empty"
          - repeat:
              while_visible: "More"
              max: 3
              steps:
                - tap: "More"
          - wait_for: "Inbox"

        targets:
          - iphone
        """
        let md = MigrateCommand.convertYAMLToSkillMd(content: yaml, filePath: "nested.yaml")

        XCTAssertTrue(md.contains("## Steps"), "the prose stays for an AI")
        XCTAssertTrue(md.contains("\n## Replay\n\n```yaml\nsteps:\n  # open the inbox first\n  - launch: \"Mail\"\n"))
        XCTAssertFalse(md.contains("  - iphone"), "the block stops where the steps do")
        XCTAssertEqual(lines(blockSteps(md)), lines(SkillParser.parseSteps(from: yaml)))
        XCTAssertEqual(blockSteps(md)?.count, 5)
    }

    func testMigratingASkillWithNoStepsWritesNoReplayBlock() {
        let md = MigrateCommand.convertYAMLToSkillMd(
            content: "name: Empty\napp: Clock\nsteps:\n", filePath: "empty.yaml")
        XCTAssertEqual(SkillMdReplay.block(in: md), .absent)
    }

    func testGeneratedSkillReplaysTheStepsItsProseNames() {
        let screens = [
            ExploredScreen(
                index: 0,
                elements: [TapPoint(text: "General", tapX: 205, tapY: 340, confidence: 0.95)],
                hints: [], actionType: nil, arrivedVia: nil, screenshotBase64: "img0"),
            ExploredScreen(
                index: 1,
                elements: [TapPoint(text: "About", tapX: 205, tapY: 200, confidence: 0.95)],
                hints: [], actionType: "tap", arrivedVia: "General", screenshotBase64: "img1"),
        ]
        let md = SkillMdGenerator.generate(appName: "Settings", goal: "", screens: screens)

        XCTAssertTrue(md.contains("1. Launch **Settings**"))
        XCTAssertTrue(md.contains("3. Tap \"General\""))
        XCTAssertEqual(lines(blockSteps(md)), [
            "launch: \"Settings\"", "wait_for: \"General\"", "tap: \"General\"", "wait_for: \"About\"",
        ])
    }

    /// Every step kind a writer can name with a plain value writes back to a line
    /// that parses to the same step.
    func testEveryWritableStepRoundTripsThroughTheBlock() {
        let steps = SkillStepKind.allCases.map { kind -> SkillStep in
            switch kind {
            case .measure: return SkillParser.parseStep(key: kind.rawValue, rawValue: "{ tap: \"Login\", until: \"Home\" }")
            case .drag: return SkillParser.parseStep(key: kind.rawValue, rawValue: "{ from: \"A\", to: \"B\" }")
            case .switchTarget: return SkillParser.parseStep(key: kind.rawValue, rawValue: "{ kind: ios, app: \"Notes\" }")
            case .scene:
                return SkillParser.parseStep(
                    key: kind.rawValue, rawValue: "{ skill: \"play\", max_frames: 6, max_tokens: 9, max_seconds: 9 }")
            case .condition: return SkillParser.parseStep(key: kind.rawValue, rawValue: "visible \"Allow\" -> tap: Allow")
            case .repeatUntil: return SkillParser.parseStep(key: kind.rawValue, rawValue: "until visible \"Done\", max 3 -> swipe: up")
            case .expectChange: return SkillParser.parseStep(key: kind.rawValue, rawValue: "tap: Next")
            case .launch, .tap, .type, .clearField, .pressKey, .swipe, .waitFor, .assertVisible,
                 .assertNotVisible, .screenshot, .home, .openURL, .shake, .scrollTo, .resetApp,
                 .setNetwork, .longPress:
                return SkillParser.parseStep(key: kind.rawValue, rawValue: "General")
            }
        }
        let writable = steps.filter { $0.nestedText != nil }
        guard let section = SkillMdReplay.section(steps: writable) else {
            return XCTFail("every writable step has a kind")
        }
        let md = "---\nname: All\napp: X\n---\n\n" + section.joined(separator: "\n") + "\n"
        XCTAssertEqual(lines(blockSteps(md)), lines(writable))
        XCTAssertEqual(Set(writable.compactMap(\.kind)).count, writable.count, "one step per kind")
    }
}
