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
// ABOUTME: Tests for skill discovery and resolution of SKILL.md files.
// ABOUTME: Covers findSkillFiles, discoverSkills and resolveSkill; a YAML file in a skills directory is no skill.

import XCTest
import HelperLib
@testable import mirroir_mcp

extension SkillToolsTests {

    // MARK: - findSkillFiles

    func testFindSkillFilesFindsSkillMdFilesOnly() {
        createFile("a.yaml", content: "name: A")
        createFile("b.md", content: "---\nname: B\n---\n\nBody")
        createFile("c.txt", content: "not a skill")
        createFile("apps/clock/drift-defaults.yaml", content: "version: 1")

        XCTAssertEqual(SkillLibrary.findSkillFiles(in: tmpDir), ["b.md"])
    }

    // MARK: - discoverSkills with .md

    func testDiscoverMdFiles() {
        // Create a skill dir structure that mimics what discoverSkills expects
        let skillDir = tmpDir + "/skills"
        createFile("skills/test.md",
                    content: "---\nname: MD Skill\n---\n\nDescription here.",
                    baseDir: tmpDir)

        // Directly test findSkillFiles and extractSkillHeader on the dir
        let files = SkillLibrary.findSkillFiles(in: skillDir)
        XCTAssertEqual(files, ["test.md"])

        let filePath = skillDir + "/" + files[0]
        let info = SkillFrontMatter.extractSkillHeader(from: filePath, source: "local")
        XCTAssertEqual(info.name, "MD Skill")
        XCTAssertEqual(info.description, "Description here.")
    }

    // MARK: - resolveSkill with .md

    func testResolveMdFile() {
        createFile("test.md", content: "---\nname: MD Test\n---\n\nBody")
        let (path, ambiguous) = SkillLibrary.resolveSkill(
            name: "test", dirs: [tmpDir])
        XCTAssertNotNil(path)
        XCTAssertTrue(path!.hasSuffix("test.md"))
        XCTAssertTrue(ambiguous.isEmpty)
    }

    func testResolveMdWithExplicitExtension() {
        createFile("test.md", content: "---\nname: MD\n---\n\nBody")
        let (path, _) = SkillLibrary.resolveSkill(
            name: "test.md", dirs: [tmpDir])
        XCTAssertNotNil(path)
        XCTAssertTrue(path!.hasSuffix("test.md"))
    }

    func testResolveMdInSubdirectory() {
        createFile("apps/slack/send.md",
                    content: "---\nname: Send\n---\n\nBody")
        let (path, ambiguous) = SkillLibrary.resolveSkill(
            name: "apps/slack/send", dirs: [tmpDir])
        XCTAssertNotNil(path)
        XCTAssertTrue(path!.hasSuffix("send.md"))
        XCTAssertTrue(ambiguous.isEmpty)
    }
}
