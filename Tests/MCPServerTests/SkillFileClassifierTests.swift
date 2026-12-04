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
// ABOUTME: Tests for SkillFileClassifier and the skill list discoverSkills builds from it.
// ABOUTME: READMEs, APP.md files and patterns are left out; a YAML file in a skills directory is no skill.

import XCTest
@testable import mirroir_mcp

final class SkillFileClassifierTests: XCTestCase {

    private var skillsDir = ""

    override func setUpWithError() throws {
        skillsDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("skill-classifier-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: skillsDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: skillsDir)
    }

    private func write(_ relPath: String, _ content: String) throws {
        let path = skillsDir + "/" + relPath
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try content.write(toFile: path, atomically: true, encoding: .utf8)
    }

    private static let skillMd = """
        ---
        version: 1
        name: Set Alarm
        app: Clock
        ---

        Create a new alarm in the Clock app

        ## Steps

        1. Launch **Clock**
        """

    private static let skillYaml = """
        name: Set Alarm
        app: Clock
        description: Create a new alarm

        steps:
          - launch: "Clock"
        """

    // MARK: - Classifier

    func testSkillMdIsASkill() {
        XCTAssertTrue(SkillFileClassifier.isSkill(content: Self.skillMd))
    }

    func testReadmeWithoutFrontMatterIsNotASkill() {
        let readme = "# mirroir-skills\n\nCommunity skills.\n\n---\n\nname: x\napp: y\n---\n"
        XCTAssertFalse(SkillFileClassifier.isSkill(content: readme))
    }

    func testAppMdIsNotASkill() {
        let appMd = "---\nversion: 1\napp: Weather\nspotlight_name: Weather\n---\n\n# Weather\n"
        XCTAssertFalse(SkillFileClassifier.isSkill(content: appMd))
    }

    func testElementPatternIsNotASkill() {
        let pattern = "---\nversion: 1\nname: toggle-row\nplatform: ios\n---\n\n# Toggle Row\n"
        XCTAssertFalse(SkillFileClassifier.isSkill(content: pattern))
    }

    // MARK: - discoverSkills

    func testDiscoveryListsOnlySkills() throws {
        try write("README.md", "# Skills\n\nHow to contribute.\n")
        try write("patterns/apps/weather/APP.md",
                  "---\nversion: 1\napp: Weather\nspotlight_name: Weather\n---\n\n# Weather\n")
        try write("patterns/elements/toggle-row.md",
                  "---\nversion: 1\nname: toggle-row\nplatform: ios\n---\n\n# Toggle Row\n")
        try write("skills/apps/clock/set-alarm.md", Self.skillMd)

        let names = SkillLibrary.discoverSkills(in: [skillsDir]).map(\.name)
        XCTAssertEqual(names, ["Set Alarm"])
    }

    /// A skills directory holds SKILL.md skills only: a YAML file in it is no skill,
    /// with or without a SKILL.md of the same name beside it.
    func testYamlFilesInASkillsDirectoryAreNotSkills() throws {
        try write("legacy/apps/clock/set-alarm.yaml", Self.skillYaml)
        try write("apps/clock/stopwatch.yaml", Self.skillYaml.replacingOccurrences(of: "Set Alarm", with: "Stopwatch"))
        try write("skills/apps/clock/set-alarm.md", Self.skillMd)

        let skills = SkillLibrary.discoverSkills(in: [skillsDir])
        XCTAssertEqual(skills.map(\.name), ["Set Alarm"])
        XCTAssertEqual(skills.first?.description, "Create a new alarm in the Clock app")
        XCTAssertEqual(SkillLibrary.exactSkillCopies(name: "apps/clock/stopwatch", dirs: [skillsDir]), [])
        XCTAssertEqual(SkillLibrary.exactSkillCopies(name: "apps/clock/stopwatch.yaml", dirs: [skillsDir]), [])
    }
}
