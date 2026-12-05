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
// ABOUTME: Tests for skill helper functions: YAML discovery, header parsing, env var substitution.
// ABOUTME: Uses temporary directories to simulate project-local and global skill layouts.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class SkillToolsTests: XCTestCase {

    var tmpDir: String!

    override func setUp() {
        super.setUp()
        tmpDir = NSTemporaryDirectory() + "skill-tests-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(
            atPath: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: tmpDir)
        super.tearDown()
    }

    // MARK: - findYAMLFiles

    func testFindYAMLFilesEmpty() {
        let results = SkillLibrary.findYAMLFiles(in: tmpDir)
        XCTAssertTrue(results.isEmpty)
    }

    func testFindYAMLFilesFlat() {
        createFile("a.yaml", content: "name: A")
        createFile("b.yaml", content: "name: B")
        createFile("c.txt", content: "not yaml")

        let results = SkillLibrary.findYAMLFiles(in: tmpDir)
        XCTAssertEqual(results, ["a.yaml", "b.yaml"])
    }

    func testFindYAMLFilesNested() {
        createFile("apps/slack/send.yaml", content: "name: Send")
        createFile("apps/calendar/event.yaml", content: "name: Event")
        createFile("testing/login.yaml", content: "name: Login")

        let results = SkillLibrary.findYAMLFiles(in: tmpDir)
        XCTAssertEqual(results, [
            "apps/calendar/event.yaml",
            "apps/slack/send.yaml",
            "testing/login.yaml",
        ])
    }

    func testFindYAMLFilesNonexistentDir() {
        let results = SkillLibrary.findYAMLFiles(in: "/nonexistent-path-xyz")
        XCTAssertTrue(results.isEmpty)
    }

    // MARK: - extractYAMLValue

    func testExtractSimpleValue() {
        let result = SkillFrontMatter.extractYAMLValue(from: "name: My Skill", key: "name")
        XCTAssertEqual(result, "My Skill")
    }

    func testExtractDoubleQuotedValue() {
        let result = SkillFrontMatter.extractYAMLValue(from: "name: \"Quoted Name\"", key: "name")
        XCTAssertEqual(result, "Quoted Name")
    }

    func testExtractSingleQuotedValue() {
        let result = SkillFrontMatter.extractYAMLValue(from: "name: 'Single Quoted'", key: "name")
        XCTAssertEqual(result, "Single Quoted")
    }

    func testExtractEmptyValue() {
        let result = SkillFrontMatter.extractYAMLValue(from: "name:", key: "name")
        XCTAssertEqual(result, "")
    }

    func testExtractValueWithExtraSpaces() {
        let result = SkillFrontMatter.extractYAMLValue(from: "name:   spaced  out  ", key: "name")
        XCTAssertEqual(result, "spaced  out")
    }

    // MARK: - extractSkillHeader (inline YAML)

    func testHeaderSimpleInline() {
        let yaml = """
        name: Send Message
        app: Slack
        description: Send a DM to someone
        steps:
          - launch: "Slack"
        """
        let info = SkillFrontMatter.extractSkillHeader(
            from: yaml, fallbackName: "fallback", source: "test")
        XCTAssertEqual(info.name, "Send Message")
        XCTAssertEqual(info.description, "Send a DM to someone")
        XCTAssertEqual(info.source, "test")
    }

    func testHeaderMissingName() {
        let yaml = """
        app: Weather
        description: Check the forecast
        steps:
          - launch: "Weather"
        """
        let info = SkillFrontMatter.extractSkillHeader(
            from: yaml, fallbackName: "my-skill", source: "global")
        XCTAssertEqual(info.name, "my-skill")
        XCTAssertEqual(info.description, "Check the forecast")
    }

    func testHeaderMissingDescription() {
        let yaml = """
        name: Quick Test
        app: Settings
        steps:
          - launch: "Settings"
        """
        let info = SkillFrontMatter.extractSkillHeader(
            from: yaml, fallbackName: "fallback", source: "local")
        XCTAssertEqual(info.name, "Quick Test")
        XCTAssertEqual(info.description, "")
    }

    func testHeaderBlockScalarFolded() {
        let yaml = """
        name: Multi Line
        app: Notes
        description: >
          This is a long description
          that spans multiple lines
          in folded style.
        steps:
          - launch: "Notes"
        """
        let info = SkillFrontMatter.extractSkillHeader(
            from: yaml, fallbackName: "fallback", source: "test")
        XCTAssertEqual(info.name, "Multi Line")
        XCTAssertEqual(info.description,
            "This is a long description that spans multiple lines in folded style.")
    }

    func testHeaderBlockScalarLiteral() {
        let yaml = """
        name: Literal Block
        description: |
          Line one
          Line two
        steps:
          - launch: "App"
        """
        let info = SkillFrontMatter.extractSkillHeader(
            from: yaml, fallbackName: "fallback", source: "test")
        XCTAssertEqual(info.name, "Literal Block")
        XCTAssertEqual(info.description, "Line one Line two")
    }

    func testHeaderBlockScalarStrip() {
        let yaml = """
        name: Strip Block
        description: >-
          Stripped trailing newline
        steps:
          - launch: "App"
        """
        let info = SkillFrontMatter.extractSkillHeader(
            from: yaml, fallbackName: "fallback", source: "test")
        XCTAssertEqual(info.name, "Strip Block")
        XCTAssertEqual(info.description, "Stripped trailing newline")
    }

    func testHeaderEmptyContent() {
        let info = SkillFrontMatter.extractSkillHeader(
            from: "", fallbackName: "empty", source: "test")
        XCTAssertEqual(info.name, "empty")
        XCTAssertEqual(info.description, "")
    }

    func testHeaderBlockScalarStopsAtNextKey() {
        let yaml = """
        name: Block Stop
        description: >
          Description content here
        app: Calendar
        steps:
          - launch: "Calendar"
        """
        let info = SkillFrontMatter.extractSkillHeader(
            from: yaml, fallbackName: "fallback", source: "test")
        XCTAssertEqual(info.description, "Description content here")
    }

    // MARK: - extractSkillHeader (from file)

    func testHeaderFromFile() {
        let path = createFile("test.md", content: """
        ---
        name: File Test
        description: Read from disk
        app: App
        ---
        """)
        let info = SkillFrontMatter.extractSkillHeader(
            from: path, source: "local")
        XCTAssertEqual(info.name, "File Test")
        XCTAssertEqual(info.description, "Read from disk")
    }

    func testHeaderFromMissingFile() {
        let info = SkillFrontMatter.extractSkillHeader(
            from: tmpDir + "/nonexistent.md", source: "local")
        XCTAssertEqual(info.name, "nonexistent")
        XCTAssertEqual(info.description, "")
    }

    // MARK: - EnvPlaceholders.substitute

    func testSubstituteWithEnvVar() {
        setenv("SKILL_TEST_VAR", "hello", 1)
        defer { unsetenv("SKILL_TEST_VAR") }

        let result = EnvPlaceholders.substitute(in: "say ${SKILL_TEST_VAR}")
        XCTAssertEqual(result, "say hello")
    }

    func testSubstituteWithDefault() {
        unsetenv("SKILL_UNSET_VAR")

        let result = EnvPlaceholders.substitute(in: "city: ${SKILL_UNSET_VAR:-Montreal}")
        XCTAssertEqual(result, "city: Montreal")
    }

    func testSubstituteUnsetNoDefault() {
        unsetenv("SKILL_MISSING_VAR")

        let result = EnvPlaceholders.substitute(in: "value: ${SKILL_MISSING_VAR}")
        XCTAssertEqual(result, "value: ${SKILL_MISSING_VAR}")
    }

    func testSubstituteEnvOverridesDefault() {
        setenv("SKILL_SET_VAR", "actual", 1)
        defer { unsetenv("SKILL_SET_VAR") }

        let result = EnvPlaceholders.substitute(in: "${SKILL_SET_VAR:-fallback}")
        XCTAssertEqual(result, "actual")
    }

    func testSubstituteMultipleVars() {
        setenv("SKILL_A", "alpha", 1)
        setenv("SKILL_B", "beta", 1)
        defer { unsetenv("SKILL_A"); unsetenv("SKILL_B") }

        let result = EnvPlaceholders.substitute(in: "${SKILL_A} and ${SKILL_B}")
        XCTAssertEqual(result, "alpha and beta")
    }

    func testSubstituteNoPlaceholders() {
        let input = "plain text with no variables"
        let result = EnvPlaceholders.substitute(in: input)
        XCTAssertEqual(result, input)
    }

    func testSubstituteSingleBracesUntouched() {
        let input = "AI var: {commute_time}"
        let result = EnvPlaceholders.substitute(in: input)
        XCTAssertEqual(result, input)
    }

    func testSubstituteEmptyDefault() {
        unsetenv("SKILL_EMPTY_DEFAULT")

        let result = EnvPlaceholders.substitute(in: "val=${SKILL_EMPTY_DEFAULT:-}")
        XCTAssertEqual(result, "val=")
    }

    // MARK: - resolveSkill

    func testResolveExactPath() {
        createFile("apps/slack/send-message.md", content: "name: Send")
        let (path, ambiguous) = SkillLibrary.resolveSkill(
            name: "apps/slack/send-message", dirs: [tmpDir])
        XCTAssertNotNil(path)
        XCTAssertTrue(path!.hasSuffix("apps/slack/send-message.md"))
        XCTAssertTrue(ambiguous.isEmpty)
    }

    func testResolveBasenameUnique() {
        createFile("apps/slack/send-message.md", content: "name: Send")
        let (path, ambiguous) = SkillLibrary.resolveSkill(
            name: "send-message", dirs: [tmpDir])
        XCTAssertNotNil(path)
        XCTAssertTrue(path!.hasSuffix("send-message.md"))
        XCTAssertTrue(ambiguous.isEmpty)
    }

    func testResolveBasenameAmbiguous() {
        createFile("apps/slack/send-message.md", content: "name: Slack Send")
        createFile("apps/teams/send-message.md", content: "name: Teams Send")
        let (path, ambiguous) = SkillLibrary.resolveSkill(
            name: "send-message", dirs: [tmpDir])
        XCTAssertNil(path)
        XCTAssertEqual(ambiguous.count, 2)
    }

    func testResolveFolderSuffixPicksTheMatchingSkill() {
        // A cloned skills repo nests skills under skills/, so no exact path matches.
        createFile("skills/apps/mail/read-unread.md", content: "name: Mail")
        createFile("skills/apps/messages/read-unread.md", content: "name: Messages")
        for name in ["mail/read-unread", "apps/mail/read-unread", "apps/mail/read-unread.md"] {
            let (path, ambiguous) = SkillLibrary.resolveSkill(name: name, dirs: [tmpDir])
            XCTAssertEqual(path.map { ($0 as NSString).pathComponents.suffix(2).joined(separator: "/") },
                           "mail/read-unread.md", name)
            XCTAssertTrue(ambiguous.isEmpty, name)
        }
        let (bare, both) = SkillLibrary.resolveSkill(name: "read-unread", dirs: [tmpDir])
        XCTAssertNil(bare)
        XCTAssertEqual(both.count, 2)
        let (partial, none) = SkillLibrary.resolveSkill(name: "ail/read-unread", dirs: [tmpDir])
        XCTAssertNil(partial, "a folder name must match whole")
        XCTAssertTrue(none.isEmpty)
    }

    func testResolveNotFound() {
        let (path, ambiguous) = SkillLibrary.resolveSkill(
            name: "nonexistent", dirs: [tmpDir])
        XCTAssertNil(path)
        XCTAssertTrue(ambiguous.isEmpty)
    }

    func testResolveLocalOverridesGlobal() {
        let localDir = tmpDir + "/local"
        let globalDir = tmpDir + "/global"
        try? FileManager.default.createDirectory(
            atPath: localDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(
            atPath: globalDir, withIntermediateDirectories: true)
        createFile("local/test.md", content: "name: Local", baseDir: tmpDir)
        createFile("global/test.md", content: "name: Global", baseDir: tmpDir)

        let (path, _) = SkillLibrary.resolveSkill(
            name: "test", dirs: [localDir, globalDir])
        XCTAssertNotNil(path)
        XCTAssertTrue(path!.contains("/local/"))
    }

    func testResolveSameRelPathInBothDirsIsNotAmbiguous() {
        let localDir = tmpDir + "/local"
        let globalDir = tmpDir + "/global"
        try? FileManager.default.createDirectory(
            atPath: localDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(
            atPath: globalDir, withIntermediateDirectories: true)
        // Same relative path in both dirs (e.g., marketplace cloned to both)
        createFile("local/apps/settings/list-apps.md",
            content: "name: Local List", baseDir: tmpDir)
        createFile("global/apps/settings/list-apps.md",
            content: "name: Global List", baseDir: tmpDir)

        let (path, ambiguous) = SkillLibrary.resolveSkill(
            name: "list-apps", dirs: [localDir, globalDir])
        XCTAssertNotNil(path, "Same rel path in both dirs should resolve, not be ambiguous")
        XCTAssertTrue(ambiguous.isEmpty)
        XCTAssertTrue(path!.contains("/local/"))
    }

    func testResolveNeverPicksAYamlFile() {
        createFile("test.yaml", content: "name: Test")
        XCTAssertNil(SkillLibrary.resolveSkill(name: "test", dirs: [tmpDir]).path)
        XCTAssertNil(SkillLibrary.resolveSkill(name: "test.yaml", dirs: [tmpDir]).path)
    }

    // MARK: - skillStem

    func testSkillStemYaml() {
        XCTAssertEqual(SkillLibrary.skillStem("apps/slack/send.yaml"), "apps/slack/send")
    }

    func testSkillStemMd() {
        XCTAssertEqual(SkillLibrary.skillStem("apps/slack/send.md"), "apps/slack/send")
    }

    func testSkillStemNoExtension() {
        XCTAssertEqual(SkillLibrary.skillStem("apps/slack/send"), "apps/slack/send")
    }

    // MARK: - Helpers

    @discardableResult
    func createFile(
        _ relativePath: String,
        content: String,
        baseDir: String? = nil
    ) -> String {
        let base = baseDir ?? tmpDir!
        let fullPath = base + "/" + relativePath
        let dir = (fullPath as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(
            atPath: dir, withIntermediateDirectories: true)
        try? content.write(toFile: fullPath, atomically: true, encoding: .utf8)
        return fullPath
    }
}
