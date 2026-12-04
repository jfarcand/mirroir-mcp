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
// ABOUTME: Reads a skill's front matter: its name and description, and one key's value from a YAML line.
// ABOUTME: Discovery, migrate, the parsers and save_compiled read headers through it.

import Foundation
import HelperLib

/// The front-matter readers every skill format shares.
enum SkillFrontMatter {

    /// Extract name and description from a SKILL.md's front matter; the file name
    /// stands in for a missing name.
    static func extractSkillHeader(from path: String, source: String) -> SkillLibrary.SkillInfo {
        let fallbackName = ((path as NSString).lastPathComponent as NSString).deletingPathExtension

        let content: String
        do {
            content = try String(contentsOfFile: path, encoding: .utf8)
        } catch {
            DebugLog.log("SkillFrontMatter", "Failed to read skill header at \(path): \(error)")
            return SkillLibrary.SkillInfo(name: fallbackName, description: "", source: source)
        }

        let header = SkillMdParser.parseHeader(content: content, fallbackName: fallbackName)
        return SkillLibrary.SkillInfo(name: header.name, description: header.description, source: source)
    }

    /// Parse skill header from YAML content string.
    static func extractSkillHeader(
        from content: String,
        fallbackName: String,
        source: String
    ) -> SkillLibrary.SkillInfo {
        let header = SkillParser.parseYAMLHeader(content: content)
        return SkillLibrary.SkillInfo(
            name: header.name.isEmpty ? fallbackName : header.name,
            description: header.description, source: source)
    }

    /// Extract the value portion of a simple "key: value" YAML line, stripping quotes.
    static func extractYAMLValue(from line: String, key: String) -> String {
        let afterKey = line.dropFirst(key.count + 1) // drop "key:"
        return SkillParser.stripQuotes(afterKey.trimmingCharacters(in: .whitespaces))
    }
}
