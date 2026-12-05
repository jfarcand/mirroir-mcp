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
// ABOUTME: Tests that a skill name given by a caller cannot name a file outside the skill directories.
// ABOUTME: Uses real files in a temporary directory: a skill inside the directory and a file beside it.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class SkillNameContainmentTests: XCTestCase {

    private var root: URL!
    private var skillDir: String { root.appendingPathComponent("skills").path }

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("skill-name-containment-\(UUID().uuidString)")
        let apps = root.appendingPathComponent("skills/apps/clock")
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        try "inside".write(to: apps.appendingPathComponent("set-timer.md"), atomically: true, encoding: .utf8)
        // Files a skill name must never reach: beside the skill directory, not in it.
        try "outside".write(to: root.appendingPathComponent("outside.md"), atomically: true, encoding: .utf8)
        try "outside".write(to: root.appendingPathComponent("outside.yaml"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    // MARK: - The rule

    func testANameUnderTheDirectoryStaysInside() {
        XCTAssertTrue(SkillNameContainment.staysInside("set-timer"))
        XCTAssertTrue(SkillNameContainment.staysInside("apps/clock/set-timer.md"))
        XCTAssertTrue(SkillNameContainment.staysInside("apps/./clock/set-timer"))
        XCTAssertTrue(SkillNameContainment.staysInside("apps/..clock/set..timer"),
                      "dots inside a component climb nowhere")
    }

    func testANameThatClimbsOutDoesNotStayInside() {
        XCTAssertFalse(SkillNameContainment.staysInside("../outside"))
        XCTAssertFalse(SkillNameContainment.staysInside("apps/../../outside.md"))
        XCTAssertFalse(SkillNameContainment.staysInside("apps/clock/.."))
        XCTAssertFalse(SkillNameContainment.staysInside(".."))
    }

    func testAnAbsoluteNameDoesNotStayInside() {
        XCTAssertFalse(SkillNameContainment.staysInside("/etc/outside.md"))
        XCTAssertFalse(SkillNameContainment.staysInside(root.appendingPathComponent("outside.md").path))
    }

    // MARK: - Resolution

    /// The files exist where the names point, so only the rule keeps them out.
    func testANameThatClimbsOutResolvesToNoFile() {
        for name in ["../outside", "../outside.md", "../outside.yaml", "apps/../../outside",
                     "apps/clock/../../../outside.md"] {
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: skillDir + "/" + name + (name.hasSuffix(".md") || name.hasSuffix(".yaml") ? "" : ".md")),
                          "\(name) must point at a real file for this test to prove anything")
            XCTAssertEqual(SkillLibrary.exactSkillCopies(name: name, dirs: [skillDir]), [], name)
            let resolved = SkillLibrary.resolveSkill(name: name, dirs: [skillDir])
            XCTAssertNil(resolved.path, name)
            XCTAssertEqual(resolved.ambiguous, [], name)
        }
    }

    func testAnAbsoluteNameResolvesToNoFile() {
        let outside = root.appendingPathComponent("outside.md").path
        XCTAssertEqual(SkillLibrary.exactSkillCopies(name: outside, dirs: [skillDir]), [])
        XCTAssertNil(SkillLibrary.resolveSkill(name: outside, dirs: [skillDir]).path)
    }

    func testANameUnderTheDirectoryStillResolves() {
        let expected = skillDir + "/apps/clock/set-timer.md"
        XCTAssertEqual(SkillLibrary.exactSkillCopies(name: "apps/clock/set-timer", dirs: [skillDir]), [expected])
        XCTAssertEqual(SkillLibrary.resolveSkill(name: "apps/clock/set-timer.md", dirs: [skillDir]).path, expected)
        XCTAssertEqual(SkillLibrary.resolveSkill(name: "set-timer", dirs: [skillDir]).path, expected)
    }

    /// The CLI runners resolve over the same copies, so they refuse the same names.
    func testTheRunnerResolverFindsNoSkillForANameThatClimbsOut() {
        XCTAssertEqual(RunnerSkillResolver.resolve(name: "../outside.yaml", dirs: [skillDir]), .notFound)
    }

    func testALinkInsideTheFolderThatPointsOutsideResolvesToNoFile() throws {
        let outside = NSTemporaryDirectory() + "outside-\(UUID().uuidString).md"
        try "secret".write(toFile: outside, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: outside) }
        let folder = NSTemporaryDirectory() + "skills-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        try FileManager.default.createSymbolicLink(atPath: folder + "/link.md", withDestinationPath: outside)
        try "steps".write(toFile: folder + "/real.md", atomically: true, encoding: .utf8)
        XCTAssertEqual(SkillLibrary.exactSkillCopies(name: "link", dirs: [folder]), [])
        XCTAssertEqual(SkillLibrary.exactSkillCopies(name: "real", dirs: [folder]), [folder + "/real.md"])
    }
}
