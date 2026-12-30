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
// ABOUTME: Tells whether a text on screen matches one of the skip patterns, for the explorer and for live taps alike.
// ABOUTME: A plain pattern matches as a case-insensitive substring, a /pattern/ as a case-insensitive regular expression.

import Foundation

/// Skip patterns, compiled once. An entry wrapped in slashes whose regular
/// expression does not compile matches literally, slashes included.
struct SkipPatternMatcher: Sendable {
    private enum Test {
        case regex(NSRegularExpression)
        case substring(String)
    }

    private let tests: [(pattern: String, test: Test)]

    init(_ patterns: [String]) {
        tests = patterns.map { pattern in
            if pattern.count > 2, pattern.hasPrefix("/"), pattern.hasSuffix("/"),
               let regex = try? NSRegularExpression(
                   pattern: String(pattern.dropFirst().dropLast()),
                   options: [.caseInsensitive]) {
                return (pattern, .regex(regex))
            }
            return (pattern, .substring(pattern.lowercased()))
        }
    }

    func matches(_ text: String) -> Bool { firstMatch(in: text) != nil }

    /// The first pattern that matches `text`, as it was written.
    func firstMatch(in text: String) -> String? {
        let lowered = text.lowercased()
        let range = NSRange(text.startIndex..., in: text)
        return tests.first {
            switch $0.test {
            case .regex(let regex): return regex.firstMatch(in: text, range: range) != nil
            case .substring(let part): return lowered.contains(part)
            }
        }?.pattern
    }
}
