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
// ABOUTME: Reads a YAML skill's header (the keys before its step list) and YAML inline arrays.
// ABOUTME: The one header scanner skill discovery, parsing and `migrate` share.

import Foundation

extension SkillParser {

    /// The header fields of a YAML skill. A field the header does not name is empty.
    struct YAMLHeader: Equatable {
        var name: String = ""
        var app: String = ""
        var description: String = ""
        var iosMin: String = ""
        var locale: String = ""
        var tags: [String] = []
    }

    /// Values of `description:` that open a YAML block scalar, whose text is the
    /// indented lines that follow.
    static let blockScalarIndicators: Set<String> = [">", "|", ">-", "|-"]

    /// The header of a YAML skill: the top-level keys before its `steps:` or
    /// `targets:` list. A block-scalar `description:` folds its indented
    /// continuation lines into one line; values lose their surrounding quotes.
    static func parseYAMLHeader(content: String) -> YAMLHeader {
        var header = YAMLHeader()
        var collectingDescription = false

        for line in content.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed == "steps:" || trimmed == "targets:" { break }

            if collectingDescription {
                if line.hasPrefix(" ") || line.hasPrefix("\t") {
                    if !trimmed.isEmpty {
                        header.description = header.description.isEmpty
                            ? trimmed : header.description + " " + trimmed
                    }
                    continue
                }
                collectingDescription = false
            }

            if trimmed.hasPrefix("name:") {
                header.name = SkillFrontMatter.extractYAMLValue(from: trimmed, key: "name")
            } else if trimmed.hasPrefix("app:") {
                header.app = SkillFrontMatter.extractYAMLValue(from: trimmed, key: "app")
            } else if trimmed.hasPrefix("description:") {
                let value = SkillFrontMatter.extractYAMLValue(from: trimmed, key: "description")
                if blockScalarIndicators.contains(value) {
                    collectingDescription = true
                    header.description = ""
                } else {
                    header.description = value
                }
            } else if trimmed.hasPrefix("ios_min:") {
                header.iosMin = SkillFrontMatter.extractYAMLValue(from: trimmed, key: "ios_min")
            } else if trimmed.hasPrefix("locale:") {
                header.locale = SkillFrontMatter.extractYAMLValue(from: trimmed, key: "locale")
            } else if trimmed.hasPrefix("tags:") {
                header.tags = parseInlineArray(SkillFrontMatter.extractYAMLValue(from: trimmed, key: "tags"))
            }
        }
        return header
    }

    /// A YAML inline array such as `["a", 'b', c]`, each item trimmed and
    /// unquoted, empty items dropped. A value without brackets is a plain YAML
    /// scalar, so it is one item (none when empty), never split on its commas.
    static func parseInlineArray(_ raw: String) -> [String] {
        let value = raw.trimmingCharacters(in: .whitespaces)
        guard value.hasPrefix("[") && value.hasSuffix("]") else {
            return value.isEmpty ? [] : [value]
        }
        return value.dropFirst().dropLast().components(separatedBy: ",").compactMap { item in
            let trimmed = item.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty ? nil : stripQuotes(trimmed)
        }
    }
}
