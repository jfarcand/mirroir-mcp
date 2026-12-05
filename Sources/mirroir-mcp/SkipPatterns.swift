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
// ABOUTME: Merges an exploration's skip patterns: per-app, then global, then built-in, duplicates collapsed.
// ABOUTME: Case is ignored when collapsing, and the first source's spelling is kept.

/// The skip patterns an exploration applies, from their three sources.
enum SkipPatterns {

    /// Merge three layers of skip patterns with duplicate collapsing.
    /// Order of precedence is preserved so logs can attribute a match to its
    /// authoritative source (per-app wins over global wins over built-in).
    static func merge(
        builtIn: [String], global: [String], perApp: [String]
    ) -> [String] {
        var seen = Set<String>()
        var merged: [String] = []
        // Per-app first so it claims the canonical casing when permissions.json
        // uses different capitalization for the same pattern.
        for pattern in perApp + global + builtIn {
            let key = pattern.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            merged.append(pattern)
        }
        return merged
    }
}
