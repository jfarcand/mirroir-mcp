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
// ABOUTME: Tests the SKILL.md `## Replay` block: present, absent and malformed, written and read back.
// ABOUTME: Also the loader's precedence: a fresh compiled file beats the block, which beats nothing.

import XCTest
@testable import mirroir_mcp

/// The steps of `content`'s `## Replay` block; nil when it is absent or malformed.
private func blockSteps(_ content: String) -> [SkillStep]? {
    guard case .yaml(let yaml) = SkillMdReplay.block(in: content) else { return nil }
    return SkillParser.parseSteps(from: yaml)
}

/// Steps as the YAML step lines they write back to: `SkillStep` is not Equatable.
func replayLines(_ steps: [SkillStep]?) -> [String]? {
    steps?.map { $0.nestedText ?? $0.displayName }
}

final class SkillMdReplayTests: XCTestCase {

    private let header = "---\nversion: 1\nname: Timer\napp: Clock\n---\n\nStart a timer.\n\n## Steps\n\n1. Launch **Clock**\n"

    func testABlockReadsItsStepsWithTheYamlGrammar() {
        let content = header + """

            ## Replay

            ```yaml
            steps:
              - launch: "Clock"
              - tap: "Timer"
              - type: "${TIMER_NAME}"
              - home
            ```

            ## Notes

            ```yaml
            steps:
              - tap: "Not replayed"
            ```
            """
        XCTAssertEqual(replayLines(blockSteps(content)), replayLines([
            .launch(appName: "Clock"), .tap(label: "Timer"), .type(text: "${TIMER_NAME}"), .home,
        ]))
    }

    func testAFileWithNoReplaySectionHasNoBlock() {
        XCTAssertEqual(SkillMdReplay.block(in: header), .absent)
        XCTAssertNil(blockSteps(header))
    }

    func testAReplayHeadingInsideAFencedExampleIsNoBlock() {
        let readme = "# Skills\n\n````markdown\n## Replay\n\n```yaml\nsteps:\n  - home\n```\n````\n"
        XCTAssertEqual(SkillMdReplay.block(in: readme), .absent)
    }

    func testMalformedBlocksSayWhatIsWrong() {
        func reason(_ section: String) -> String? {
            guard case .malformed(let why) = SkillMdReplay.block(in: header + "\n" + section) else { return nil }
            return why
        }
        XCTAssertEqual(reason("## Replay\n\nNo block here.\n\n## Next\n\n```yaml\nsteps:\n  - home\n```\n"),
                       "its ## Replay section holds no ```yaml block")
        XCTAssertEqual(reason("## Replay\n\n```yaml\nsteps:\n  - home\n"),
                       "its ## Replay ```yaml block is never closed")
        XCTAssertEqual(reason("## Replay\n\n```yaml\n- home\n```\n"),
                       "its ## Replay block has no `steps:` list")
        XCTAssertEqual(reason("## Replay\n\n```yaml\nsteps:\n```\n"),
                       "its ## Replay block lists no steps")
    }

    func testAWrittenSectionReadsBackAsTheSameSteps() {
        let steps: [SkillStep] = [
            .launch(appName: "Clock"), .tap(label: "Timer"), .pressKey(keyName: "return", modifiers: []),
            .waitFor(label: "Start", timeoutSeconds: nil), .home,
        ]
        guard let section = SkillMdReplay.section(steps: steps) else {
            return XCTFail("every step here can be written")
        }
        let content = header + "\n" + section.joined(separator: "\n") + "\n"
        XCTAssertEqual(replayLines(blockSteps(content)), replayLines(steps))
    }

    func testASectionIsNotWrittenForAStepWithNoKind() {
        XCTAssertNil(SkillMdReplay.section(steps: [.home, .skipped(stepType: "remember", reason: "AI only")]))
    }
}

extension SkillFileLoaderTests {

    private var replayBlock: String {
        "\n\n## Replay\n\n```yaml\nsteps:\n  - launch: \"Example\"\n  - type: \"${MIRROIR_REPLAY_TEST_USER}\"\n```\n"
    }

    func testASkillMdWithAReplayBlockLoadsItsSteps() throws {
        setenv("MIRROIR_REPLAY_TEST_USER", "alice", 1)
        defer { unsetenv("MIRROIR_REPLAY_TEST_USER") }
        let path = try write("login.md", loginMd + replayBlock)

        XCTAssertTrue(SkillFileLoader.isReplayable(filePath: path))
        XCTAssertFalse(SkillFileLoader.hasNoReplaySource(path))
        XCTAssertEqual(replayLines(try SkillFileLoader.load(filePath: path).steps),
                       ["launch: \"Example\"", "type: \"alice\""])
        XCTAssertEqual(replayLines(try SkillFileLoader.load(filePath: path, substitutingEnv: false).steps),
                       ["launch: \"Example\"", "type: \"${MIRROIR_REPLAY_TEST_USER}\""])
    }

    func testAFreshCompiledFileBeatsTheReplayBlock() throws {
        let path = try write("login.md", loginMd + replayBlock)
        try saveCompiled(for: path, steps: recordedLoginSteps)

        let steps = try SkillFileLoader.load(filePath: path).steps
        XCTAssertEqual(steps.count, recordedLoginSteps.count)
        XCTAssertEqual(replayLines(Array(steps.prefix(2))), ["launch: \"Example\"", "tap: \"Sign In\""])
    }

    func testAStaleCompiledFileGivesWayToTheReplayBlock() throws {
        let path = try write("login.md", loginMd + replayBlock)
        try saveCompiled(for: path, steps: recordedLoginSteps)
        _ = try write("login.md", loginMd + "\nEdited.\n" + replayBlock)

        XCTAssertEqual(replayLines(try SkillFileLoader.load(filePath: path, substitutingEnv: false).steps),
                       ["launch: \"Example\"", "type: \"${MIRROIR_REPLAY_TEST_USER}\""])
    }

    /// A Markdown file that is no SKILL.md (no front matter naming `name` and `app`)
    /// never runs implicitly, even when it shows a `## Replay` block.
    func testAReadmeWithAReplayBlockIsNeitherDiscoveredNorGlobbed() throws {
        _ = try write("README.md", "# Skills\n\n## Replay\n\n```yaml\nsteps:\n  - home\n```\n")

        XCTAssertEqual(TestRunner.discoverAllSkillFiles(in: [tmpDir]), [])
        XCTAssertThrowsError(try TestRunner.resolveSkillFiles([tmpDir + "/*"]))
    }

    func testAMalformedReplayBlockIsRefusedWithItsReason() throws {
        let path = try write("login.md", loginMd + "\n\n## Replay\n\n```yaml\nsteps:\n  - home\n")

        XCTAssertFalse(SkillFileLoader.hasNoReplaySource(path), "a broken block is reported, not ignored")
        XCTAssertThrowsError(try SkillFileLoader.load(filePath: path)) { error in
            guard case SkillFileLoaderError.malformedReplay(let failed, let reason) = error else {
                return XCTFail("expected malformedReplay, got \(error)")
            }
            XCTAssertEqual(failed, path)
            XCTAssertEqual(reason, "its ## Replay ```yaml block is never closed")
        }
    }

    func testATargetStepInTheBlockIsNoHeaderField() throws {
        let path = try write("login.md", loginMd + "\n\n## Replay\n\n```yaml\nsteps:\n"
            + "  - target:\n      kind: ios\n      app: \"Notes\"\n  - home\n```\n")

        let skill = try SkillFileLoader.load(filePath: path)
        XCTAssertEqual(skill.targets, [])
        XCTAssertEqual(skill.kind, "")
        XCTAssertEqual(skill.steps.count, 2)
        XCTAssertEqual(replayLines(skill.steps)?.last, "home")
    }
}
