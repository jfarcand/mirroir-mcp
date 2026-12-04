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
// ABOUTME: Reads the two list shapes pattern files put under a markdown section heading.
// ABOUTME: `- item` bullets and `key: value` lines, shared by the COMPONENT.md, recipe and APP.md parsers.

import Foundation

/// Bullet and key-value list reading for markdown section bodies.
/// Pure transformation, no I/O.
enum MarkdownList {

    /// The items of a `- item` list in `text`, trimmed, in order.
    /// Lines that are not bullets and bullets with no text are skipped.
    static func bullets(in text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("- ") }
            .map { String($0.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// The `key: value` pairs in `text`, written either `- key: value` or
    /// `key: value`, keyed by key; a repeated key keeps its last value.
    static func keyValues(in text: String) -> [String: String] {
        var result: [String: String] = [:]
        for pair in keyValuePairs(in: text) {
            result[pair.key] = pair.value
        }
        return result
    }

    /// The `key: value` lines in `text` in the order written, either
    /// `- key: value` or `key: value`. The value is everything after the first
    /// colon, trimmed; a line with no colon or an empty key is skipped.
    static func keyValuePairs(in text: String) -> [(key: String, value: String)] {
        text.components(separatedBy: .newlines).compactMap { line in
            var stripped = line.trimmingCharacters(in: .whitespaces)
            if stripped.hasPrefix("- ") {
                stripped = String(stripped.dropFirst(2))
            }
            guard let colonIndex = stripped.firstIndex(of: ":") else { return nil }
            let key = String(stripped[..<colonIndex]).trimmingCharacters(in: .whitespaces)
            let value = String(stripped[stripped.index(after: colonIndex)...])
                .trimmingCharacters(in: .whitespaces)
            return key.isEmpty ? nil : (key, value)
        }
    }
}
