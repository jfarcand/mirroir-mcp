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
// ABOUTME: Decides whether a skill name given by a caller stays inside the skill directory it is joined to.
// ABOUTME: Skill resolution asks it before touching the disk, so a name can never point at a file outside.

import Foundation

/// A skill name is a path under a skill directory: `set-timer`,
/// `slack/send-message`, `apps/clock/set-timer.md`. Resolution joins the name a
/// caller gives to each directory (`SkillLibrary.exactSkillCopies`), and
/// `get_skill` returns the file it finds, so a name with a parent-directory
/// component would read a file the skill directories do not hold. An absolute
/// path is no skill name either: it names a place on the disk, not one under a
/// skill directory.
enum SkillNameContainment {

    /// What separates the components of a skill name.
    static let separator: Character = "/"

    /// The component that names the parent directory.
    static let parentComponent = ".."

    /// Whether `name` stays inside the directory it is joined to: a relative
    /// path with no parent-directory component.
    static func staysInside(_ name: String) -> Bool {
        guard name.first != separator else { return false }
        return !name.split(separator: separator).contains { $0 == parentComponent }
    }

    /// Whether the file at `path` is still inside `directory` once symbolic
    /// links are followed on both sides: a link inside a skill folder that
    /// points elsewhere on the disk does not make that file a skill.
    static func isInside(_ path: String, _ directory: String) -> Bool {
        let file = URL(fileURLWithPath: path).standardized.resolvingSymlinksInPath().path
        let root = URL(fileURLWithPath: directory).standardized.resolvingSymlinksInPath().path
        return file.hasPrefix(root + "/")
    }
}
