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
// ABOUTME: Fills a skill's ${VAR} and ${VAR:-default} placeholders, and finds the placeholder behind a value.
// ABOUTME: Used when a skill is read, parsed or compiled, so a recorded value goes back to its placeholder.

import Foundation
import HelperLib

/// The `${VAR}` placeholders a skill writes for values it takes from the environment.
enum EnvPlaceholders {

    /// Matches `${VAR_NAME}` and `${VAR_NAME:-default_value}`.
    static let pattern =
        "\\$\\{([A-Za-z_][A-Za-z0-9_]*)(?::-((?:[^}]|\\}(?!\\}))*?))?\\}"

    /// The `${VAR}` placeholder of `source` whose environment value is exactly `value`,
    /// or nil: the inverse of `substitute` for one skill's value. An AI sees a
    /// skill with its variables resolved, so a value it records (a user name, a password)
    /// is stored as its placeholder and stays out of the compiled file. Only a whole
    /// value is matched (a short value such as `on` must not rewrite the inside of
    /// `Done`), and only a variable set in the environment: a default is written in the
    /// skill itself, and mapping every label equal to it would tie unrelated steps to it.
    static func placeholder(resolvingTo value: String, in source: String) -> String? {
        guard !value.isEmpty,
              let regex = try? NSRegularExpression(pattern: pattern) else {
            return nil
        }
        let env = ProcessInfo.processInfo.environment
        let range = NSRange(source.startIndex..., in: source)
        for match in regex.matches(in: source, range: range) {
            guard let fullRange = Range(match.range, in: source),
                  let nameRange = Range(match.range(at: 1), in: source),
                  env[String(source[nameRange])] == value else { continue }
            return String(source[fullRange])
        }
        return nil
    }

    /// Replace ${VAR} and ${VAR:-default} placeholders with values from `env`
    /// (the process environment unless given).
    /// When a default is specified via `:-`, it is used if the env var is unset.
    /// Unresolved variables without defaults are left as-is so the AI can flag them.
    static func substitute(
        in text: String, env: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        var result = text

        let regex: NSRegularExpression
        do {
            regex = try NSRegularExpression(pattern: pattern)
        } catch {
            DebugLog.log("EnvPlaceholders", "Regex compilation failed: \(error)")
            return result
        }

        let nsRange = NSRange(result.startIndex..., in: result)
        let matches = regex.matches(in: result, range: nsRange)

        // Process matches in reverse order to preserve string indices
        for match in matches.reversed() {
            guard let varRange = Range(match.range(at: 1), in: result),
                  let fullRange = Range(match.range, in: result) else {
                continue
            }
            let varName = String(result[varRange])

            if let value = env[varName] {
                result.replaceSubrange(fullRange, with: value)
            } else if match.range(at: 2).location != NSNotFound,
                      let defaultRange = Range(match.range(at: 2), in: result) {
                let defaultValue = String(result[defaultRange])
                result.replaceSubrange(fullRange, with: defaultValue)
            }
            // No env var and no default — leave as-is for the AI to flag
        }

        return result
    }
}
