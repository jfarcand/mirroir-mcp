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
// ABOUTME: Tests the one YAML skill header scanner and inline-array parser on SkillParser.
// ABOUTME: Discovery, parsing, SKILL.md front matter and `migrate` all read headers through them.

import XCTest
@testable import mirroir_mcp

final class SkillParserHeaderTests: XCTestCase {

    func testHeaderReadsEveryFieldAndStopsAtSteps() {
        let yaml = """
        name: "About"
        app: 'Settings'
        description: >
          Opens About
          and reads it.
        ios_min: "17.0"
        locale: en_US
        tags: ["settings", 'device-info']
        steps:
          - launch: "Settings"
          - name: "not the header"
        """
        let header = SkillParser.parseYAMLHeader(content: yaml)
        XCTAssertEqual(header, SkillParser.YAMLHeader(
            name: "About", app: "Settings", description: "Opens About and reads it.",
            iosMin: "17.0", locale: "en_US", tags: ["settings", "device-info"]))
    }

    func testHeaderPastTwentyLinesIsRead() {
        let padding = String(repeating: "# comment\n", count: 25)
        let header = SkillParser.parseYAMLHeader(content: padding + "name: Late\nsteps:\n")
        XCTAssertEqual(header.name, "Late")
    }

    func testDiscoveryFallsBackToTheFileNameForAnEmptyName() {
        let info = SkillFrontMatter.extractSkillHeader(
            from: "name:\nsteps:\n  - home\n", fallbackName: "from-file", source: "local")
        XCTAssertEqual(info.name, "from-file")
    }

    func testInlineArrayWithoutBracketsIsOneItem() {
        XCTAssertEqual(SkillParser.parseInlineArray("a, b"), ["a, b"])
        XCTAssertEqual(SkillParser.parseInlineArray(""), [])
        XCTAssertEqual(SkillParser.parseInlineArray("[ \"a\" , , 'b', c ]"), ["a", "b", "c"])
    }

    func testMigrateAndSkillMdReadTagsAlike() {
        let yaml = "name: x\napp: y\ntags: [solo, \"duo\"]\nsteps:\n  - home\n"
        let md = MigrateCommand.convertYAMLToSkillMd(content: yaml, filePath: "x.yaml")
        let frontMatter = SkillMdParser.extractFrontMatter(content: md)
        XCTAssertEqual(SkillMdParser.extractArrayValue(from: frontMatter, key: "tags"),
                       ["solo", "duo"])
    }
}
