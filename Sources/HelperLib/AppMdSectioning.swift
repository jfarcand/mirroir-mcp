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
// ABOUTME: Splits APP.md content into YAML frontmatter and H2 markdown sections.
// ABOUTME: Shared by mirroir-mcp's AppDescriptionParser and FakeMirroring's AppPackLoader.

import Foundation

/// Frontmatter + H2 section extraction for APP.md files.
/// Pure transformation, no I/O.
public enum AppMdSectioning {

    public struct Result: Sendable {
        public let frontMatter: [String: String]
        public let sections: [String: String]
    }

    /// Walk `content` line-by-line, populating frontmatter (between `---` delimiters)
    /// and a dictionary of H2 section bodies keyed by their heading text.
    ///
    /// Front matter follows YAML comment rules: a line starting with `#` is a
    /// comment, and a `#` preceded by whitespace outside quotes ends the value —
    /// `version: 1   # schema major` reads as `1`. An indented line belongs to
    /// the nested map of the key above it (the runner's `drift_defaults:`), so
    /// it is not a key of its own.
    public static func extract(content: String) -> Result {
        var frontMatter: [String: String] = [:]
        var sections: [String: String] = [:]
        var currentSection: String?
        var currentBody: [String] = []
        var inFrontMatter = false
        var frontMatterDone = false

        for line in content.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed == "---" {
                if !frontMatterDone && !inFrontMatter {
                    inFrontMatter = true
                    continue
                } else if inFrontMatter {
                    inFrontMatter = false
                    frontMatterDone = true
                    continue
                }
            }

            if inFrontMatter {
                if trimmed.hasPrefix("#") || line.first?.isWhitespace == true { continue }
                let parts = trimmed.split(separator: ":", maxSplits: 1)
                if parts.count == 2 {
                    let key = parts[0].trimmingCharacters(in: .whitespaces)
                    let value = stripInlineComment(String(parts[1]))
                        .trimmingCharacters(in: .whitespaces)
                    frontMatter[key] = value
                }
                continue
            }

            if trimmed.hasPrefix("## ") {
                if let section = currentSection {
                    sections[section] = currentBody.joined(separator: "\n")
                }
                currentSection = String(trimmed.dropFirst(3))
                currentBody = []
            } else if trimmed.hasPrefix("# ") {
                // H1 title — skip
            } else {
                currentBody.append(line)
            }
        }
        if let section = currentSection {
            sections[section] = currentBody.joined(separator: "\n")
        }
        return Result(frontMatter: frontMatter, sections: sections)
    }

    /// `value` up to its YAML inline comment: the first `#` that opens the
    /// value or follows whitespace, outside single or double quotes.
    /// A `#` inside a word (`C#`) or inside quotes is part of the value.
    static func stripInlineComment(_ value: String) -> String {
        var quote: Character?
        var previous: Character = " "
        var end = value.endIndex
        for index in value.indices {
            let character = value[index]
            if let open = quote {
                if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "#" && previous.isWhitespace {
                end = index
                break
            }
            previous = character
        }
        return String(value[..<end])
    }
}
