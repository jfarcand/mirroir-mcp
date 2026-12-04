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
// ABOUTME: Decides whether a Markdown file in a skills directory is a skill.
// ABOUTME: A SKILL.md names its name and app; documents, APP.md files and pattern data do not.

import Foundation

/// Tells a skill apart from the other Markdown files a skills directory holds
/// (READMEs, `APP.md` app descriptions, element and screen patterns, archetype
/// stubs). The rule is the skill format's own required fields
/// (docs/skills-marketplace.md): a SKILL.md opens with front matter naming
/// `name` and `app`.
enum SkillFileClassifier {

    /// Front-matter delimiter a SKILL.md opens with.
    static let frontMatterDelimiter = "---"

    /// Whether `content` is a SKILL.md: its first non-blank line opens its front
    /// matter, which names both `name` and `app`. A `---` rule further down a
    /// document is not front matter.
    static func isSkill(content: String) -> Bool {
        let firstLine = content.components(separatedBy: .newlines)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard firstLine?.trimmingCharacters(in: .whitespaces) == frontMatterDelimiter else {
            return false
        }
        let frontMatter = SkillMdParser.extractFrontMatter(content: content)
        return SkillMdParser.extractStringValue(from: frontMatter, key: "name") != nil
            && SkillMdParser.extractStringValue(from: frontMatter, key: "app") != nil
    }
}
