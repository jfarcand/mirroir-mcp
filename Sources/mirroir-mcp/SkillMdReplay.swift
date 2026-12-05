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
// ABOUTME: Reads and writes a SKILL.md's `## Replay` section: one fenced yaml block holding `steps:`.
// ABOUTME: The steps use the YAML step grammar SkillParser reads, so the CLI replays them without an AI.

import Foundation

/// The `## Replay` section of a SKILL.md: the steps `mirroir test` and
/// `mirroir compile` run when the skill has no fresh `.compiled.json`: the
/// heading, then a fenced `yaml` block whose content is `steps:` followed by
/// the step list (`  - launch: "Clock"`, `  - tap: "Timer"`).
///
/// Pure transformation, no I/O.
enum SkillMdReplay {

    /// The heading that opens the section.
    static let heading = "## Replay"

    /// What a SKILL.md's `## Replay` section holds.
    enum Block: Equatable {
        /// The file has no `## Replay` section.
        case absent
        /// The section's fenced block cannot be replayed, with the reason.
        case malformed(String)
        /// The fenced block's content: `steps:` and its list.
        case yaml(String)
    }

    /// The `## Replay` section of `content`: the content of the first fenced
    /// `yaml` block between its heading and the next heading, which must hold a
    /// `steps:` list of at least one step.
    static func block(in content: String) -> Block {
        let lines = content.components(separatedBy: .newlines)
        // A heading inside a fenced example (a document showing the format) is none.
        // A fence closes on a line of at least as many backticks as opened it.
        var openFence: Int?
        var found: Int?
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let ticks = trimmed.prefix { $0 == "`" }.count
            if ticks >= 3 {
                if let open = openFence {
                    if ticks >= open, trimmed.count == ticks { openFence = nil }
                } else {
                    openFence = ticks
                }
            } else if openFence == nil, trimmed == heading {
                found = index
                break
            }
        }
        guard let headingIndex = found else { return .absent }

        var body: [String]?
        for line in lines[(headingIndex + 1)...] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if var open = body {
                if trimmed.hasPrefix("```") {
                    return checked(open.joined(separator: "\n"))
                }
                open.append(line)
                body = open
            } else if trimmed.hasPrefix("```yaml") || trimmed.hasPrefix("```yml") {
                body = []
            } else if trimmed.hasPrefix("#") {
                break
            }
        }
        return body == nil
            ? .malformed("its \(heading) section holds no ```yaml block")
            : .malformed("its \(heading) ```yaml block is never closed")
    }

    /// The `## Replay` section for `stepLines`, each one step written as the
    /// YAML step grammar reads it (`tap: "General"`, `home`).
    static func section(stepLines: [String]) -> [String] {
        [heading, "", "```yaml", "steps:"]
            + stepLines.map { "  - \($0)" }
            + ["```"]
    }

    /// The section for `steps`, or nil when one of them cannot be written back
    /// (`SkillStep.nestedText`) or is no runnable step kind.
    static func section(steps: [SkillStep]) -> [String]? {
        var stepLines: [String] = []
        for step in steps {
            guard step.kind != nil, let line = step.nestedText else { return nil }
            stepLines.append(line)
        }
        return section(stepLines: stepLines)
    }

    /// The section for a YAML skill: its `steps:` list copied line for line, nested
    /// lines and comments included, up to where `SkillParser.parseSteps` stops reading
    /// (the first non-indented line that is no list item). Nil when the skill lists
    /// no steps.
    static func section(yamlSkill content: String) -> [String]? {
        var stepLines: [String]?
        for line in content.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard var open = stepLines else {
                if trimmed == "steps:" { stepLines = [] }
                continue
            }
            let indented = line.hasPrefix(" ") || line.hasPrefix("\t")
            if !indented, !trimmed.isEmpty, !trimmed.hasPrefix("- ") { break }
            open.append(line)
            stepLines = open
        }
        guard var lines = stepLines else { return nil }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }
        guard !SkillParser.parseSteps(from: (["steps:"] + lines).joined(separator: "\n")).isEmpty else {
            return nil
        }
        return [heading, "", "```yaml", "steps:"] + lines + ["```"]
    }

    private static func checked(_ yaml: String) -> Block {
        let lines = yaml.components(separatedBy: .newlines)
        guard lines.contains(where: { $0.trimmingCharacters(in: .whitespaces) == "steps:" }) else {
            return .malformed("its \(heading) block has no `steps:` list")
        }
        guard !SkillParser.parseSteps(from: yaml).isEmpty else {
            return .malformed("its \(heading) block lists no steps")
        }
        return .yaml(yaml)
    }
}
